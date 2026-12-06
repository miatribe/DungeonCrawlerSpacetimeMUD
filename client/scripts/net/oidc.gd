class_name Oidc
extends RefCounted
## The login handshake, answered once: PKCE, what a redirect brought back, and the ID token. The
## provider-agnostic half of signing in (OpenID Connect, not one provider's quirks), so the same code sits
## in front of Discord and, if needed, SpacetimeAuth with two URLs and one audience changing.
##
## PURE and autoload-free: every function answers from plain strings, no network. The transports (page
## redirect, loopback listener, token POST) belong to the caller that owns a node.
##
## ONE HOME FOR EACH ARITHMETIC:
##  * base64url — JWT/PKCE use the URL alphabet WITHOUT padding; Godot's Marshalls wants standard WITH
##    padding. A hand-rolled swap breaks every token whose length isn't a multiple of 4.
##  * PKCE — code_challenge = base64url(sha256(verifier)), padding stripped; verifier 43-128 unreserved
##    chars (RFC 7636). A second spelling fails only for SOME random bytes.
##  * percent-escaping — HTTPClient has no escape method in Godot 4, so this is the only place allowed to
##    call String.uri_encode() on a parameter (an unescaped redirect_uri is the classic silent breakage).
##  * claims — aud is a string OR an array, so audience() always answers an array; iss/sub are read as
##    STRINGS, never widened to numbers (a snowflake is 18-19 digits; reading a number where the server
##    hashes a string is two identities for one player).
##
## VERIFIES NO SIGNATURE and decides no token acceptable: decode_jwt() will decode a forged token, so every
## answer here is DISPLAY-ONLY. The gate is elsewhere — Maincloud checks the signature against the issuer's
## JWKS, the reducer checks iss and aud. A client trusting its own decoded claims is how a stranger inherits
## somebody's house.

## RFC 7636: 43-128 unreserved chars. 64 random bytes encode to 86 base64url chars, inside the band.
const VERIFIER_BYTES := 64
## The fallback alphabet when Crypto is unavailable; make_verifier() says so rather than quietly downgrading
## (the difference is "someone may guess your login").
const VERIFIER_ALPHABET := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
## Clock skew tolerated for expiry, in seconds. NOT a contract number — a UI decision, so it lives in no JSON.
const EXPIRY_SKEW_SECONDS := 60

# -- PKCE -------------------------------------------------------------------

## crypto/rng arrive as ARGUMENTS so a headless tool can drive this with a deterministic source and still
## exercise the real path.
static func make_verifier(crypto: Crypto = null, rng: RandomNumberGenerator = null) -> String:
	var bytes := _random_bytes(crypto, VERIFIER_BYTES)
	if not bytes.is_empty():
		return b64url_encode(bytes)
	var source := rng if rng != null else RandomNumberGenerator.new()
	if rng == null:
		source.randomize()
	push_warning("Oidc: no Crypto available, PKCE verifier from the fallback RNG")
	var out := ""
	for _i in VERIFIER_BYTES:
		out += VERIFIER_ALPHABET[source.randi_range(0, VERIFIER_ALPHABET.length() - 1)]
	return out

## "" for an empty verifier rather than the digest of nothing, so a caller that never generated one cannot
## silently send a challenge nobody asked for.
static func code_challenge(verifier: String) -> String:
	if verifier.is_empty():
		return ""
	var hc := HashingContext.new()
	if hc.start(HashingContext.HASH_SHA256) != OK:
		return ""
	if hc.update(verifier.to_utf8_buffer()) != OK:
		return ""
	return b64url_encode(hc.finish())

## A `state` to bind a redirect to this attempt (and a nonce, for the flows that want one).
static func make_state(crypto: Crypto = null, rng: RandomNumberGenerator = null) -> String:
	var bytes := _random_bytes(crypto, 16)
	if not bytes.is_empty():
		return bytes.hex_encode()
	var source := rng if rng != null else RandomNumberGenerator.new()
	if rng == null:
		source.randomize()
	return "%08x%08x" % [source.randi(), source.randi()]

## Both halves of the PKCE pairing: verifier stays on the device, challenge goes upstream.
static func make_pkce_pair(crypto: Crypto = null, rng: RandomNumberGenerator = null) -> Dictionary:
	var verifier := make_verifier(crypto, rng)
	return { "verifier": verifier, "challenge": code_challenge(verifier) }

## Godot 4.7's generate_random_bytes() returns a PackedByteArray directly; some 4.x returned [error, bytes].
## Both are read here, anything else is empty (make_verifier() falls back and SAYS so). The LENGTH is the tell:
## 64 Crypto bytes encode to 86 base64url chars; 64 fallback alphabet chars are 64.
static func _random_bytes(crypto: Crypto, count: int) -> PackedByteArray:
	if crypto == null:
		return PackedByteArray()
	var result: Variant = crypto.generate_random_bytes(count)
	var bytes: PackedByteArray = PackedByteArray()
	if typeof(result) == TYPE_PACKED_BYTE_ARRAY:
		bytes = result
	elif typeof(result) == TYPE_ARRAY and (result as Array).size() == 2 			and result[0] == OK and result[1] is PackedByteArray:
		bytes = result[1]
	return bytes if bytes.size() == count else PackedByteArray()

# -- the authorization request, and the token request ------------------------

## The base is NEVER escaped (it is a URL, not a value); parameters are escaped and joined in a FIXED order so
## two calls with the same arguments answer the same string (a provider that hashes what it received must not
## see a different request each run).
static func authorize_url(base: String, params: Dictionary) -> String:
	var query := _joined_query(params)
	if query.is_empty():
		return base
	return base + ("&" if base.contains("?") else "?") + query

## Form-encoded, the only content type both providers accept. Sorted for the same reason; no base (a body, not a URL).
static func form_body(params: Dictionary) -> String:
	return _joined_query(params)

## ONE escaping rule, one home: String.uri_encode() is spelled nowhere else in the project.
static func _joined_query(params: Dictionary) -> String:
	var keys := params.keys()
	keys.sort()
	var parts := PackedStringArray()
	for k: String in keys:
		parts.append("%s=%s" % [k.uri_encode(), str(params[k]).uri_encode()])
	return "&".join(parts)

# -- what the redirect brought back ------------------------------------------

## Read a redirect's ?query and/or #fragment into one dictionary. Both, because the code flow answers in the
## query and fragment flows after a #; the desktop loopback sees ONLY the query (a browser never sends a fragment
## to a server) while the web build reads both off window.location. Values percent-decoded; a key with no value is "".
static func parse_response(url: String) -> Dictionary:
	var out := {}
	var cut := url.find("#")
	var head := url if cut < 0 else url.substr(0, cut)
	var fragment := "" if cut < 0 else url.substr(cut + 1)
	var q := head.find("?")
	if q >= 0:
		_fill_pairs(head.substr(q + 1), out)
	_fill_pairs(fragment, out)
	return out

static func _fill_pairs(blob: String, into: Dictionary) -> void:
	if blob.is_empty():
		return
	for pair: String in blob.split("&", false):
		var eq := pair.find("=")
		var key := pair if eq < 0 else pair.substr(0, eq)
		var value := "" if eq < 0 else pair.substr(eq + 1)
		into[key.uri_decode()] = value.uri_decode()

## error is a first-class answer, not a crash: access_denied (a player who changed their mind) deserves a
## different sentence from a malformed redirect.
static func redirect_error(params: Dictionary) -> String:
	return str(params.get("error", ""))

static func redirect_code(params: Dictionary) -> String:
	return str(params.get("code", ""))

## Empty on EITHER side is a failure, not a pass: a caller that sent no state has nothing to bind to, and a
## redirect carrying none was not produced by the provider it claims to be.
static func state_matches(sent: String, got: String) -> bool:
	if sent.is_empty() or got.is_empty():
		return false
	return sent == got

# -- the token response -------------------------------------------------------

## error WINS over everything: a 400 {"error":"invalid_grant"} carries no token, and a caller reading
## .access_token off it would connect with an empty token.
static func parse_token_response(body: Variant) -> Dictionary:
	var none := {
		"error": "unparsable response", "id_token": "", "access_token": "",
		"refresh_token": "", "expires_in": 0,
	}
	if typeof(body) != TYPE_DICTIONARY:
		return none
	var obj := body as Dictionary
	var err := str(obj.get("error", ""))
	if not err.is_empty():
		var desc := str(obj.get("error_description", ""))
		return {
			"error": err if desc.is_empty() else "%s: %s" % [err, desc],
			"id_token": "", "access_token": "", "refresh_token": "", "expires_in": 0,
		}
	return {
		"error": "",
		"id_token": str(obj.get("id_token", "")),
		"access_token": str(obj.get("access_token", "")),
		"refresh_token": str(obj.get("refresh_token", "")),
		"expires_in": int(obj.get("expires_in", 0)),
	}

# -- the ID token -------------------------------------------------------------

## Split a JWT and read its payload. NO signature check (see header): "what does the token say", safe for a label
## and an expiry, never "is this token real". {} for anything not three segments over a JSON object.
static func decode_jwt(token: String) -> Dictionary:
	if token.is_empty():
		return {}
	var segments := token.split(".", false)
	if segments.size() != 3:
		return {}
	var raw := b64url_decode(segments[1])
	if raw.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(raw.get_string_from_utf8())
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}

## The two claims SpacetimeDB hashes into an Identity. Both STRINGS: a snowflake must not be widened to an int
## ("the client read a number where the server hashed a string" is one player, two saves).
static func issuer(claims: Dictionary) -> String:
	return str(claims.get("iss", ""))

static func subject(claims: Dictionary) -> String:
	return str(claims.get("sub", ""))

## aud is a string OR an array; the answer is ALWAYS an array (the reducer's rule is "does this set contain our
## client id" — one shape to check, not two).
static func audience(claims: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var raw: Variant = claims.get("aud", "")
	if typeof(raw) == TYPE_ARRAY:
		for item: Variant in (raw as Array):
			out.append(str(item))
	elif typeof(raw) == TYPE_STRING and not (raw as String).is_empty():
		out.append(raw as String)
	return out

## The token's own expiry, seconds since the Unix epoch; 0 when it states none.
static func expires_at(claims: Dictionary) -> int:
	return int(claims.get("exp", 0))

## Expired once the clock passes exp - skew: a token valid one more second HERE is already invalid on Maincloud,
## so the client gives up slightly early. No exp = NOT expired (a non-expiring credential is real; guessing expiry
## would log players out of a credential that works).
static func is_expired(claims: Dictionary, now_seconds: float) -> bool:
	var exp := expires_at(claims)
	if exp <= 0:
		return false
	return now_seconds > float(exp) - float(EXPIRY_SKEW_SECONDS)

## sub is NEVER an answer: a snowflake is not a name. Claim NAMES are the one provider-shaped thing here, so the
## list runs standard-first.
static func display_name(claims: Dictionary) -> String:
	for key: String in ["preferred_username", "name", "global_name", "username", "nickname"]:
		var value: Variant = claims.get(key, "")
		if typeof(value) == TYPE_STRING and not (value as String).is_empty():
			return value as String
	return ""

# -- base64url ----------------------------------------------------------------

## Standard base64 with +/ swapped for -/_ and padding stripped (the JWT/PKCE alphabet). Nothing else in the
## project may spell that swap.
static func b64url_encode(bytes: PackedByteArray) -> String:
	var s := Marshalls.raw_to_base64(bytes)
	s = s.replace("+", "-").replace("/", "_")
	while s.ends_with("="):
		s = s.substr(0, s.length() - 1)
	return s

## Restore the standard alphabet and re-pad, then let Godot decode. A leftover single character is not a base64
## group at all and answers empty, so a truncated token cannot crash a caller that forgot to look.
static func b64url_decode(text: String) -> PackedByteArray:
	if text.is_empty():
		return PackedByteArray()
	var s := text.replace("-", "+").replace("_", "/")
	match s.length() % 4:
		1:
			return PackedByteArray()
		2:
			s += "=="
		3:
			s += "="
	return Marshalls.base64_to_raw(s)
