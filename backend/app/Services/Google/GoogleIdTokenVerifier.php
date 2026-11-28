<?php
declare(strict_types=1);

namespace LeenTrack\Services\Google;

use LeenTrack\Core\ApiException;
use LeenTrack\Core\Clock;

/**
 * Verifies a Google ID token the way Google documents it: RS256 signature against Google's published keys (matched by `kid`),
 * issuer, audience (our own client ids), expiry, and a VERIFIED e-mail. No library, so it also works on shared hosting without vendor/.
 */
final class GoogleIdTokenVerifier implements IdTokenVerifier
{
    private const ISSUERS = ['accounts.google.com', 'https://accounts.google.com'];
    private const SKEW = 60;

    /**
     * @param list<string> $audiences our Google client ids (web + Android server client id)
     * @param callable(bool):list<array<string,mixed>> $keys returns Google's JWKs; the bool asks for a fresh copy (a key was not found)
     */
    public function __construct(private readonly array $audiences, private $keys)
    {
    }

    public function verify(string $jwt): array
    {
        $fail = static fn (string $why): ApiException => new ApiException('invalid_google_token', 'Google sign-in could not be verified. Please try again.', 401, ['reason' => [$why]]);
        $parts = explode('.', $jwt);
        if (count($parts) !== 3 || strlen($jwt) > 4096) { throw $fail('malformed'); }
        $header = json_decode((string) self::b64u($parts[0]), true);
        $claims = json_decode((string) self::b64u($parts[1]), true);
        $sig = self::b64u($parts[2]);
        if (!is_array($header) || !is_array($claims) || $sig === null || ($header['alg'] ?? null) !== 'RS256' || !isset($header['kid']) || !is_string($header['kid'])) { throw $fail('header'); }

        $jwk = $this->find($header['kid'], false) ?? $this->find($header['kid'], true);
        if ($jwk === null) { throw $fail('unknown_key'); }
        $ok = openssl_verify($parts[0] . '.' . $parts[1], $sig, self::pem((string) $jwk['n'], (string) $jwk['e']), OPENSSL_ALGO_SHA256);
        if ($ok !== 1) { throw $fail('signature'); }

        $now = Clock::now()->getTimestamp();
        $aud = $claims['aud'] ?? null;
        $auds = is_array($aud) ? $aud : [$aud];
        if (!in_array($claims['iss'] ?? null, self::ISSUERS, true)) { throw $fail('issuer'); }
        if ($this->audiences === [] || array_intersect($this->audiences, $auds) === []) { throw $fail('audience'); }
        if (!isset($claims['exp']) || !is_numeric($claims['exp']) || (int) $claims['exp'] < $now - self::SKEW) { throw $fail('expired'); }
        if (isset($claims['iat']) && is_numeric($claims['iat']) && (int) $claims['iat'] > $now + self::SKEW) { throw $fail('issued_in_future'); }
        $sub = $claims['sub'] ?? null;
        $email = $claims['email'] ?? null;
        if (!is_string($sub) || $sub === '' || strlen($sub) > 100 || !is_string($email) || filter_var($email, FILTER_VALIDATE_EMAIL) === false) { throw $fail('claims'); }
        $verified = $claims['email_verified'] ?? false;
        if ($verified !== true && $verified !== 'true') { throw new ApiException('google_email_unverified', 'Your Google account has not verified its e-mail address, so it cannot be used to sign in.', 403); }
        return ['sub' => $sub, 'email' => strtolower($email), 'name' => isset($claims['name']) && is_string($claims['name']) ? $claims['name'] : null, 'picture' => isset($claims['picture']) && is_string($claims['picture']) ? $claims['picture'] : null];
    }

    /** @return array<string,mixed>|null */
    private function find(string $kid, bool $fresh): ?array
    {
        foreach (($this->keys)($fresh) as $k) {
            if (($k['kid'] ?? null) === $kid && ($k['kty'] ?? null) === 'RSA' && isset($k['n'], $k['e'])) { return $k; }
        }
        return null;
    }

    private static function b64u(string $s): ?string
    {
        $d = base64_decode(strtr($s, '-_', '+/') . str_repeat('=', (4 - strlen($s) % 4) % 4), true);
        return $d === false ? null : $d;
    }

    /** RSA public key (modulus + exponent) as a PEM, built by hand so no extension beyond openssl is needed. */
    public static function pem(string $n, string $e): string
    {
        $der = static function (string $tag, string $body): string {
            $len = strlen($body);
            $l = $len < 128 ? chr($len) : (static function (int $len): string { $b = ltrim(pack('N', $len), "\0"); return chr(0x80 | strlen($b)) . $b; })($len);
            return $tag . $l . $body;
        };
        $int = static function (string $x) use ($der): string { if ($x === '' || ord($x[0]) > 0x7f) { $x = "\0" . $x; } return $der("\x02", $x); };
        $rsa = $der("\x30", $int((string) self::b64u($n)) . $int((string) self::b64u($e)));
        $spki = $der("\x30", hex2bin('300d06092a864886f70d0101010500') . $der("\x03", "\x00" . $rsa));
        return "-----BEGIN PUBLIC KEY-----\n" . chunk_split(base64_encode($spki), 64, "\n") . "-----END PUBLIC KEY-----\n";
    }
}
