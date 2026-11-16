#!/usr/bin/env php
<?php
declare(strict_types=1);

/**
 * Creates an ALREADY-VERIFIED owner account with its business. For staging and first tests only (CLI only; there is no HTTP path to this).
 * The app has no sign-up screen yet and the verification e-mail points at the website, so this is how a tester gets an account.
 *   php bin/create-account.php you@example.com "Your Name" "Your Shop"            (a strong password is generated and printed ONCE)
 *   php bin/create-account.php you@example.com "Your Name" "Your Shop" "MyOwn-Passw0rd!"
 * No e-mail is sent. Delete any output file afterwards (it contains the generated password).
 */

use LeenTrack\Core\Request;
use LeenTrack\Mail\FileMailer;
use LeenTrack\Services\Container;

if (PHP_SAPI !== 'cli') { exit(1); }
[$email, $name, $shop] = [trim($argv[1] ?? ''), trim($argv[2] ?? ''), trim($argv[3] ?? '')];
$password = $argv[4] ?? '';
if (!filter_var($email, FILTER_VALIDATE_EMAIL) || $name === '' || $shop === '') {
    fwrite(STDERR, "Usage: php bin/create-account.php you@example.com \"Your Name\" \"Your Shop\" [password]\n");
    exit(2);
}
$generated = false;
if ($password === '') {
    $password = implode('-', [bin2hex(random_bytes(3)), bin2hex(random_bytes(3)), bin2hex(random_bytes(3))]) . '-Aa1!';
    $generated = true;
}

$app = require dirname(__DIR__) . '/app/bootstrap.php';
$c = new Container($app);
$c->setMailer(new FileMailer());      // in memory: nothing is sent
$req = Request::fromGlobals(['REQUEST_METHOD' => 'POST', 'REQUEST_URI' => '/cli/create-account', 'REMOTE_ADDR' => '127.0.0.1', 'CONTENT_TYPE' => 'application/json'], '');

try {
    $existing = $c->users()->findByEmail(strtolower($email));
    if ($existing !== null) {
        echo "An account for $email already exists. Nothing was changed.\n";
        exit(0);
    }
    $c->auth()->register(['email' => $email, 'password' => $password, 'full_name' => $name, 'business_name' => $shop, 'business_type' => 'retail', 'currency' => 'NGN'], $req);
    $user = $c->users()->findByEmail(strtolower($email));
    if ($user === null) { throw new RuntimeException('the account was not created'); }
    $c->users()->markEmailVerified((string) $user['id']);
} catch (Throwable $e) {
    $msg = $e instanceof \LeenTrack\Core\ApiException && $e->fields ? json_encode($e->fields) : $e->getMessage();
    fwrite(STDERR, 'Could not create the account: ' . $msg . "\n");
    exit(1);
}
echo "Account created and e-mail marked as verified.\n";
echo "  e-mail:   $email\n";
echo "  business: $shop (you are the owner)\n";
echo $generated ? "  password: $password\n  (shown only now; delete this output file afterwards, and change it in the app)\n" : "  password: the one you gave\n";
exit(0);
