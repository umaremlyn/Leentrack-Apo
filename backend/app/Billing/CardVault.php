<?php
declare(strict_types=1);

namespace LeenTrack\Billing;

use LeenTrack\Core\ApiException;

/**
 * Keeps the provider's reusable card token (never a card number) encrypted at rest: libsodium secretbox, the key derived from APP_KEY with a
 * purpose label so the same APP_KEY used elsewhere never yields the same key. Without a usable APP_KEY the vault is "off": nothing is stored
 * and automatic renewal says it is unavailable, instead of storing a token in the clear.
 */
final class CardVault
{
    private ?string $key = null;

    public function __construct(string $appKey)
    {
        $raw = str_starts_with($appKey, 'base64:') ? base64_decode(substr($appKey, 7), true) : $appKey;
        if (is_string($raw) && strlen($raw) >= 32 && function_exists('sodium_crypto_secretbox')) {
            $this->key = sodium_crypto_generichash('leentrack/auto-renew/v1', $raw, SODIUM_CRYPTO_SECRETBOX_KEYBYTES);
        }
    }

    public function available(): bool
    {
        return $this->key !== null;
    }

    public function seal(string $secret): string
    {
        if ($this->key === null) { throw new ApiException('auto_renew_unavailable', 'Automatic renewal is not available on this server.', 503); }
        $nonce = random_bytes(SODIUM_CRYPTO_SECRETBOX_NONCEBYTES);
        return rtrim(strtr(base64_encode($nonce . sodium_crypto_secretbox($secret, $nonce, $this->key)), '+/', '-_'), '=');
    }

    /** Null when it cannot be opened (wrong key, tampered, truncated): the caller treats that as "no usable card". */
    public function open(string $sealed): ?string
    {
        if ($this->key === null) { return null; }
        $bin = base64_decode(strtr($sealed, '-_', '+/'), true);
        if ($bin === false || strlen($bin) <= SODIUM_CRYPTO_SECRETBOX_NONCEBYTES + SODIUM_CRYPTO_SECRETBOX_MACBYTES) { return null; }
        $plain = sodium_crypto_secretbox_open(substr($bin, SODIUM_CRYPTO_SECRETBOX_NONCEBYTES), substr($bin, 0, SODIUM_CRYPTO_SECRETBOX_NONCEBYTES), $this->key);
        return $plain === false ? null : $plain;
    }
}
