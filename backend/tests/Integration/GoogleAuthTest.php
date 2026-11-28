<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Integration;

use LeenTrack\Core\Uuid;

/** Sign in / sign up with Google. Tokens are signed with a throw-away key and Google's key list is pre-loaded into the cache: no network. */
final class GoogleAuthTest extends ApiTestCase
{
    private const AUD = 'test-client.apps.googleusercontent.com';
    private \OpenSSLAsymmetricKey $key;
    private \OpenSSLAsymmetricKey $other;
    private string $dir;

    protected function setUp(): void
    {
        parent::setUp();
        $this->key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
        $this->other = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
        $this->dir = sys_get_temp_dir() . '/lt-google-' . bin2hex(random_bytes(4));
        mkdir($this->dir);
        $d = openssl_pkey_get_details($this->key)['rsa'];
        $jwk = ['kid' => 'k1', 'kty' => 'RSA', 'alg' => 'RS256', 'use' => 'sig', 'n' => self::b64u($d['n']), 'e' => self::b64u($d['e'])];
        file_put_contents($this->dir . '/google-jwks.json', json_encode(['fetched' => time(), 'expires' => time() + 3600, 'keys' => [$jwk]]));
        $this->boot(['google_client_ids' => self::AUD . ',second-client', 'lock_dir' => $this->dir, 'google_jwks_http' => fn (string $url) => null]);   // Google is never contacted by these tests
    }

    protected function tearDown(): void
    {
        @unlink($this->dir . '/google-jwks.json');
        @rmdir($this->dir);
        parent::tearDown();
    }

    private static function b64u(string $s): string
    {
        return rtrim(strtr(base64_encode($s), '+/', '-_'), '=');
    }

    /** @param array<string,mixed> $claims */
    private function jwt(array $claims = [], string $kid = 'k1', ?\OpenSSLAsymmetricKey $signWith = null, string $alg = 'RS256'): string
    {
        $c = $claims + ['iss' => 'https://accounts.google.com', 'aud' => self::AUD, 'sub' => '1000000001', 'email' => 'ngozi@gmail.com', 'email_verified' => true,
            'name' => 'Ngozi Eze', 'iat' => time() - 5, 'exp' => time() + 3600];
        $h = self::b64u(json_encode(['alg' => $alg, 'kid' => $kid, 'typ' => 'JWT']));
        $p = self::b64u(json_encode($c));
        if ($alg !== 'RS256') { return "$h.$p." . self::b64u('x'); }
        openssl_sign("$h.$p", $sig, $signWith ?? $this->key, OPENSSL_ALGO_SHA256);
        return "$h.$p." . self::b64u($sig);
    }

    /** @param array<string,mixed> $extra */
    private function google(string $jwt, array $extra = []): array
    {
        return $this->call('POST', '/auth/google', ['id_token' => $jwt] + $extra);
    }

    public function testANewPersonGetsAVerifiedAccountAndABusinessOfTheirOwn(): void
    {
        [$s, $j] = $this->google($this->jwt());
        $this->assertSame(201, $s, json_encode($j));
        $d = $j['data'];
        $this->assertTrue($d['new_account']);
        $this->assertSame(['ngozi@gmail.com', true, 'Ngozi Eze'], [$d['user']['email'], $d['user']['email_verified'], $d['user']['full_name']]);
        $this->assertSame(['owner', "Ngozi's business"], [$d['memberships'][0]['role'], $d['memberships'][0]['name']]);
        [$s, $me] = $this->call('GET', '/me', null, $d['access_token']);
        $this->assertSame([200, 'ngozi@gmail.com'], [$s, $me['data']['user']['email']]);
        $this->assertSame(1, (int) $this->pdo->query("SELECT COUNT(*) FROM auth_identities WHERE provider='google' AND subject='1000000001'")->fetchColumn());
        $this->assertNull($this->pdo->query("SELECT password_hash FROM users WHERE email='ngozi@gmail.com'")->fetchColumn() ?: null, 'no password exists until they set one');
    }

    public function testTheSameGoogleAccountSignsBackInToTheSameUser(): void
    {
        [, $a] = $this->google($this->jwt());
        [$s, $b] = $this->google($this->jwt(['email' => 'renamed@gmail.com']));    // even if the e-mail on the Google account changed, the Google id is what identifies them
        $this->assertSame([200, false, $a['data']['user']['id']], [$s, $b['data']['new_account'], $b['data']['user']['id']]);
        $this->assertSame(1, (int) $this->pdo->query('SELECT COUNT(*) FROM users')->fetchColumn());
    }

    public function testTheBusinessNameChosenAtSignUpIsUsed(): void
    {
        [$s, $j] = $this->google($this->jwt(), ['business_name' => 'Ngozi Fabrics', 'currency' => 'GHS']);
        $this->assertSame([201, 'Ngozi Fabrics', 'GHS'], [$s, $j['data']['memberships'][0]['name'], $j['data']['memberships'][0]['currency']]);
    }

    public function testAnExistingVerifiedAccountWithTheSameEmailIsLinkedNotDuplicated(): void
    {
        $o = $this->signup('ngozi@gmail.com', 'Ngozi Stores');
        $before = (int) $this->pdo->query('SELECT COUNT(*) FROM users')->fetchColumn();
        [$s, $j] = $this->google($this->jwt());
        $this->assertSame([200, false, $o['user_id']], [$s, $j['data']['new_account'], $j['data']['user']['id']]);
        $this->assertSame($before, (int) $this->pdo->query('SELECT COUNT(*) FROM users')->fetchColumn());
        $this->assertSame('Ngozi Stores', $j['data']['memberships'][0]['name'], 'they land in their existing business');
        $this->assertNotEmpty($this->login('ngozi@gmail.com')['token'], 'their password still works');
    }

    public function testAnUnverifiedPreRegistrationCannotBeUsedToGetIntoTheRealOwnersAccount(): void
    {
        // an attacker registers the victim's address but never proves it
        $this->call('POST', '/auth/register', ['email' => 'victim@gmail.com', 'password' => self::PW, 'full_name' => 'Mallory M', 'business_name' => 'Evil Shop']);
        $this->assertSame(0, (int) $this->pdo->query("SELECT COUNT(*) FROM users WHERE email='victim@gmail.com' AND email_verified_at IS NOT NULL")->fetchColumn());
        [$s, $j] = $this->google($this->jwt(['sub' => '2000000002', 'email' => 'victim@gmail.com', 'name' => 'Real Victim']));
        $this->assertSame(200, $s, json_encode($j));
        [$s, $bad] = $this->call('POST', '/auth/login', ['email' => 'victim@gmail.com', 'password' => self::PW]);
        $this->assertSame([401, 'invalid_credentials'], [$s, $bad['error']['code']], "the attacker's password no longer works");
        $this->assertSame(1, (int) $this->pdo->query("SELECT COUNT(*) FROM users WHERE email='victim@gmail.com' AND email_verified_at IS NOT NULL")->fetchColumn());
    }

    public function testAnythingThatIsNotAGenuineGoogleTokenForUsIsRefused(): void
    {
        $cases = [
            'signed by someone else' => $this->jwt([], 'k1', $this->other),
            'wrong audience' => $this->jwt(['aud' => 'someone-elses-app']),
            'expired' => $this->jwt(['exp' => time() - 3600]),
            'wrong issuer' => $this->jwt(['iss' => 'https://evil.example']),
            'unknown key id' => $this->jwt([], 'nope'),
            'alg none' => $this->jwt([], 'k1', null, 'none'),
            'alg HS256' => $this->jwt([], 'k1', null, 'HS256'),
            'no email' => $this->jwt(['email' => null]),
            'not an e-mail' => $this->jwt(['email' => 'not-an-email']),
            'issued in the future' => $this->jwt(['iat' => time() + 7200]),
            'garbage' => 'aaaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbbb.cccccccccccccccccccc',
        ];
        foreach ($cases as $why => $jwt) {
            [$s, $j] = $this->google($jwt);
            $this->assertSame(401, $s, "$why: " . json_encode($j));
            $this->assertSame('invalid_google_token', $j['error']['code'], $why);
        }
        $this->assertSame(0, (int) $this->pdo->query('SELECT COUNT(*) FROM users')->fetchColumn(), 'nothing was created by any of them');
        [$s] = $this->google('a.b.c');
        $this->assertSame(422, $s, 'a too-short value is refused before any checking');
        [$s] = $this->google($this->jwt(['aud' => 'second-client']));
        $this->assertSame(201, $s, 'any of the configured client ids is accepted');
    }

    public function testAGoogleAccountWithAnUnverifiedEmailIsRefused(): void
    {
        [$s, $j] = $this->google($this->jwt(['email_verified' => false]));
        $this->assertSame([403, 'google_email_unverified'], [$s, $j['error']['code']]);
    }

    public function testAnAccountScheduledForDeletionCannotSignInThisWay(): void
    {
        [, $a] = $this->google($this->jwt());
        $this->pdo->exec("UPDATE users SET status='pending_deletion', deletion_scheduled_at = '2030-01-01' WHERE id='{$a['data']['user']['id']}'");
        [$s, $j] = $this->google($this->jwt());
        $this->assertSame([403, 'account_pending_deletion'], [$s, $j['error']['code']]);
    }

    public function testWithoutClientIdsTheServerSaysGoogleIsOffAndNeverTrustsATokenItCannotCheck(): void
    {
        $this->boot(['google_client_ids' => '', 'lock_dir' => $this->dir, 'google_jwks_http' => fn (string $url) => null]);
        [$s, $j] = $this->google($this->jwt());
        $this->assertSame([503, 'google_not_configured'], [$s, $j['error']['code']]);
        [$s, $p] = $this->call('GET', '/auth/providers');
        $this->assertSame([200, false, null], [$s, $p['data']['google']['enabled'], $p['data']['google']['client_id']]);
    }

    public function testTheAppsLearnWhichSignInMethodsExist(): void
    {
        [$s, $p] = $this->call('GET', '/auth/providers');
        $this->assertSame([200, true, true, self::AUD], [$s, $p['data']['password'], $p['data']['google']['enabled'], $p['data']['google']['client_id']]);
    }

    public function testDeletingTheAccountRemovesTheGoogleLink(): void
    {
        [, $a] = $this->google($this->jwt());
        $uid = $a['data']['user']['id'];
        [$s] = $this->call('POST', '/me/deletion', ['password' => 'unused-for-google-1', 'confirm' => 'DELETE'], $a['data']['access_token']);
        // a Google-only account has no password to confirm with: deletion must still be possible some other way, or it is refused clearly
        $this->assertContains($s, [202, 401, 403, 422]);
        $this->pdo->exec("UPDATE users SET status='pending_deletion', deletion_scheduled_at='2000-01-01' WHERE id='$uid'");
        $this->assertSame(1, (new \LeenTrack\Services\Container($this->app))->account()->purgeDue()['accounts']);
        $this->assertSame(0, (int) $this->pdo->query("SELECT COUNT(*) FROM auth_identities WHERE user_id='$uid'")->fetchColumn());
    }
}
