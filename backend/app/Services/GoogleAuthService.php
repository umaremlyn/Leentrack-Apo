<?php
declare(strict_types=1);

namespace LeenTrack\Services;

use LeenTrack\Core\ApiException;
use LeenTrack\Core\Clock;
use LeenTrack\Core\Db;
use LeenTrack\Core\Request;
use LeenTrack\Core\Uuid;
use LeenTrack\Core\Validator;
use LeenTrack\Repositories\TenantRepository;
use LeenTrack\Repositories\UserRepository;
use LeenTrack\Security\PasswordHasher;
use LeenTrack\Core\RateLimiter;
use LeenTrack\Services\Google\IdTokenVerifier;
use PDO;

/**
 * "Sign in / sign up with Google". The app or website gets an ID token from Google; only THIS server decides what it means.
 *
 *  - the Google account id (`sub`) identifies the person; the e-mail alone never does;
 *  - a Google account whose e-mail Google has not verified is refused;
 *  - an existing LeenTrack account with the same e-mail is linked, because Google has just proven that e-mail is theirs.
 *    If that account's e-mail was never verified (anyone could have typed it at sign-up), its password is replaced and its sessions are
 *    ended first, so whoever pre-registered someone else's address cannot keep getting in;
 *  - a brand-new person gets an account with a verified e-mail and a business of their own (named after them until they rename it);
 *    the first-run screen then asks what kind of business it is.
 */
final class GoogleAuthService
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly ?IdTokenVerifier $verifier,
        private readonly UserRepository $users,
        private readonly TenantRepository $tenants,
        private readonly BusinessService $businesses,
        private readonly SessionService $sessions,
        private readonly \LeenTrack\Repositories\SessionRepository $sessionRepo,
        private readonly AuthService $auth,
        private readonly PasswordHasher $hasher,
        private readonly AuditService $audit,
        private readonly RateLimiter $limiter,
        private readonly bool $rateLimit,
    ) {
    }

    /** Whether the server has been given Google client ids (the apps hide the button otherwise). */
    public function enabled(): bool
    {
        return $this->verifier !== null;
    }

    /**
     * @param array<string,mixed> $body
     * @return array<string,mixed> same shape as login, plus `new_account`
     */
    public function signIn(array $body, Request $req): array
    {
        if ($this->verifier === null) { throw new ApiException('google_not_configured', 'Sign in with Google is not switched on for this server yet.', 503); }
        $v = new Validator($body);
        $v->only(['id_token', 'business_name', 'currency', 'device']);
        $token = $v->string('id_token', 20, 4096);
        $bizName = $v->string('business_name', 2, 150, false);
        $currency = $v->enum('currency', BusinessService::CURRENCIES, false, 'NGN');
        $device = $this->device($body['device'] ?? null, $v);
        $v->done();
        if ($this->rateLimit) {
            $r = $this->limiter->hit('google|' . $req->ip, 20, 600);
            if (!$r['allowed']) { throw ApiException::tooMany($r['retry_after']); }
        }
        $g = $this->verifier->verify((string) $token);

        $created = false;
        $userId = $this->userBySubject($g['sub']);
        if ($userId === null) {
            $existing = $this->users->findByEmail($g['email']);
            [$userId, $created] = Db::transaction($this->pdo, function () use ($g, $existing, $bizName, $currency, $req): array {
                if ($existing !== null) {
                    $this->guardStatus($existing);
                    if ($existing['email_verified_at'] === null) {
                        // the e-mail was never proved by the person who typed it at sign-up: take the password away and end every session
                        $this->users->setPassword((string) $existing['id'], $this->hasher->hash(bin2hex(random_bytes(24))), false);
                        $this->sessionRepo->revokeAllForUser((string) $existing['id'], 'google_claim');
                        $this->users->markEmailVerified((string) $existing['id']);
                        $this->audit->log('auth.google_claimed_unverified', $req, (string) $existing['id']);
                    }
                    $this->link((string) $existing['id'], $g);
                    return [(string) $existing['id'], false];
                }
                $uid = Uuid::v4();
                $name = $g['name'] !== null && trim($g['name']) !== '' ? trim($g['name']) : ucfirst((string) strstr($g['email'], '@', true));
                $name = mb_strlen($name) < 2 ? $name . ' ' : $name;
                $this->users->insert(['id' => $uid, 'email' => $g['email'], 'password_hash' => null, 'email_verified_at' => Clock::sql()]);
                $this->users->insertProfile($uid, mb_substr($name, 0, 150), (string) $currency, null);
                $first = explode(' ', trim($name))[0];
                $this->businesses->createFor($uid, $g['email'], mb_substr($name, 0, 150), $bizName ?? mb_substr($first, 0, 100) . "'s business", null, (string) $currency);
                $this->link($uid, $g);
                $this->audit->log('auth.google_signup', $req, $uid);
                return [$uid, true];
            });
        }
        $u = $this->users->findById($userId) ?? throw ApiException::unauthenticated();
        $this->guardStatus($u);
        $this->pdo->prepare('UPDATE auth_identities SET last_used_at = ? WHERE provider = ? AND subject = ?')->execute([Clock::sql(), 'google', $g['sub']]);
        $tokens = $this->sessions->issue($userId, $device, $req);
        $this->users->markLogin($userId);
        $this->audit->log('auth.google_login', $req, $userId);
        return $tokens + ['user' => $this->auth->userView($u), 'memberships' => $this->tenants->membershipsOf($userId), 'new_account' => $created];
    }

    private function userBySubject(string $sub): ?string
    {
        $st = $this->pdo->prepare('SELECT user_id FROM auth_identities WHERE provider = ? AND subject = ?');
        $st->execute(['google', $sub]);
        $id = $st->fetchColumn();
        return $id === false ? null : (string) $id;
    }

    /** @param array{sub:string,email:string,name:?string,picture:?string} $g */
    private function link(string $userId, array $g): void
    {
        $this->pdo->prepare('INSERT INTO auth_identities (user_id, provider, subject, email) VALUES (?,?,?,?)')->execute([$userId, 'google', $g['sub'], $g['email']]);
    }

    /** @param array<string,mixed> $u */
    private function guardStatus(array $u): void
    {
        if ($u['status'] === 'pending_deletion') {
            throw new ApiException('account_pending_deletion', 'This account is scheduled for deletion on ' . substr((string) $u['deletion_scheduled_at'], 0, 10) . '. You can cancel the deletion before then.', 403);
        }
        if ($u['status'] !== 'active') { throw new ApiException('invalid_credentials', 'This account cannot sign in.', 401); }
    }

    /** @return array{id:?string,name:?string,platform:?string} */
    private function device(mixed $d, Validator $v): array
    {
        $out = ['id' => null, 'name' => null, 'platform' => null];
        if ($d === null) { return $out; }
        if (!is_array($d)) { $v->addError('device', 'Must be an object.'); return $out; }
        $dv = new Validator($d);
        $dv->only(['id', 'name', 'platform']);
        $out['id'] = $dv->string('id', 8, 64, false);
        $out['name'] = $dv->string('name', 1, 120, false);
        $out['platform'] = $dv->enum('platform', ['android', 'ios', 'windows', 'macos', 'linux', 'web'], false);
        try { $dv->done(); } catch (ApiException $e) { foreach ($e->fields as $k => $msgs) { foreach ($msgs as $m) { $v->addError("device.$k", $m); } } }
        return $out;
    }
}
