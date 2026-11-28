<?php
declare(strict_types=1);

namespace LeenTrack\Services\Google;

/** Turns a Google ID token (a signed JWT) into trusted claims, or throws. */
interface IdTokenVerifier
{
    /** @return array{sub:string,email:string,name:?string,picture:?string} */
    public function verify(string $jwt): array;
}
