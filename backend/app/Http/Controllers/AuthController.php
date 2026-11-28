<?php
declare(strict_types=1);

namespace LeenTrack\Http\Controllers;

use LeenTrack\Core\ApiException;
use LeenTrack\Core\Request;
use LeenTrack\Core\Response;
use LeenTrack\Core\Validator;
use LeenTrack\Services\AuthService;
use LeenTrack\Services\SessionService;

final class AuthController
{
    public function __construct(private readonly AuthService $auth, private readonly SessionService $sessions, private readonly ?\LeenTrack\Services\GoogleAuthService $google = null, private readonly string $googleClientIds = '')
    {
    }

    public function register(Request $r): Response { return Response::ok($this->auth->register($r->json(), $r), [], 202); }
    public function login(Request $r): Response { return Response::ok($this->auth->login($r->json(), $r)); }
    /** Which sign-in methods this server offers, so the apps only show buttons that will work. The client id is public by design. */
    public function providers(Request $r): Response
    {
        $ids = array_values(array_filter(array_map('trim', explode(',', $this->googleClientIds))));
        return Response::ok(['password' => true, 'google' => ['enabled' => $ids !== [] && $this->google !== null, 'client_id' => $ids[0] ?? null]]);
    }

    public function google(Request $r): Response
    {
        if ($this->google === null) { throw new \LeenTrack\Core\ApiException('google_not_configured', 'Sign in with Google is not switched on for this server yet.', 503); }
        $x = $this->google->signIn($r->json(), $r);
        return Response::ok($x, [], $x['new_account'] ? 201 : 200);
    }

    public function forgot(Request $r): Response { return Response::ok($this->auth->forgotPassword($r->json(), $r), [], 202); }
    public function reset(Request $r): Response { return Response::ok($this->auth->resetPassword($r->json(), $r)); }
    public function verifyEmail(Request $r): Response { return Response::ok($this->auth->verifyEmail($r->json(), $r)); }
    public function resendVerification(Request $r): Response { return Response::ok($this->auth->resendVerification($r->json(), $r), [], 202); }

    public function refresh(Request $r): Response
    {
        $v = new Validator($r->json());
        $v->only(['refresh_token']);
        $t = $v->string('refresh_token', 20, 200);
        $v->done();
        return Response::ok($this->sessions->refresh((string) $t, $r));
    }

    public function logout(Request $r): Response
    {
        $a = $r->auth();
        if (($r->query['all'] ?? null) === '1') {
            $this->sessions->logoutAll($a->userId);
        } else {
            $this->sessions->logout($a->sessionId);
        }
        return Response::ok(['message' => 'Signed out.']);
    }

    public function changePassword(Request $r): Response { return Response::ok($this->auth->changePassword($r->auth(), $r->json(), $r)); }
}
