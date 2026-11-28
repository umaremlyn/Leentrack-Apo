<?php
declare(strict_types=1);

namespace LeenTrack\Services\Google;

use LeenTrack\Core\ApiException;

/** Google's public signing keys, cached on disk for as long as Google says (and reused if Google is briefly unreachable). */
final class GoogleJwks
{
    public const URL = 'https://www.googleapis.com/oauth2/v3/certs';

    /** @param (callable(string):?array{body:string,max_age:int})|null $http replaced in tests */
    public function __construct(private readonly string $cacheFile, private $http = null)
    {
    }

    /** @return list<array<string,mixed>> */
    public function keys(bool $fresh = false): array
    {
        $cached = is_file($this->cacheFile) ? json_decode((string) @file_get_contents($this->cacheFile), true) : null;
        if (!$fresh && is_array($cached) && ($cached['expires'] ?? 0) > time() && is_array($cached['keys'] ?? null)) { return $cached['keys']; }
        // a token naming a key we do not have asks for a refresh, but at most once a minute: junk tokens cannot make us hammer Google
        if ($fresh && is_array($cached) && is_array($cached['keys'] ?? null) && time() - (int) ($cached['fetched'] ?? 0) < 60) { return $cached['keys']; }
        $r = ($this->http ?? $this->curl(...))(self::URL);
        $doc = $r !== null ? json_decode($r['body'], true) : null;
        if (!is_array($doc) || !is_array($doc['keys'] ?? null) || $doc['keys'] === []) {
            if (is_array($cached) && is_array($cached['keys'] ?? null)) { return $cached['keys']; }   // Google unreachable: the last good keys still verify honestly
            throw new ApiException('google_unreachable', 'Could not reach Google to check the sign-in. Please try again in a moment.', 503);
        }
        @file_put_contents($this->cacheFile, json_encode(['fetched' => time(), 'expires' => time() + max(300, min(86400, (int) $r['max_age'])), 'keys' => $doc['keys']]), LOCK_EX);
        return $doc['keys'];
    }

    /** @return array{body:string,max_age:int}|null */
    private function curl(string $url): ?array
    {
        if (!function_exists('curl_init')) { return null; }
        $maxAge = 3600;
        $ch = curl_init($url);
        curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 6, CURLOPT_CONNECTTIMEOUT => 4, CURLOPT_SSL_VERIFYPEER => true, CURLOPT_SSL_VERIFYHOST => 2, CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_HEADERFUNCTION => function ($c, string $h) use (&$maxAge): int { if (preg_match('/^cache-control:.*max-age=(\d+)/i', $h, $m)) { $maxAge = (int) $m[1]; } return strlen($h); }]);
        $body = curl_exec($ch);
        $code = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
        curl_close($ch);
        return is_string($body) && $code === 200 ? ['body' => $body, 'max_age' => $maxAge] : null;
    }
}
