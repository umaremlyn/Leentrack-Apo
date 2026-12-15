#!/usr/bin/env php
<?php
declare(strict_types=1);

use LeenTrack\Core\Db;
use LeenTrack\Migration\Importer;
use LeenTrack\Migration\Manifest;
use LeenTrack\Migration\Reconciler;

/*
 * One-off import of an owner-produced export of the OLD system. Reads files only; never connects to the old system.
 *   php bin/data-migrate.php plan       <export-dir>
 *   php bin/data-migrate.php dry-run    <export-dir>                       (imports, reports, then rolls everything back)
 *   php bin/data-migrate.php import     <export-dir> --confirm-db=<name>   (writes to the configured MySQL)
 *   php bin/data-migrate.php reconcile  <export-dir> --run=<id>
 *   php bin/data-migrate.php rollback   --run=<id> --confirm-db=<name>
 *   php bin/data-migrate.php waive      --run=<id> --table=<t> --reason="…"   (owner accepts the loss of every reject of that table)
 */
if (PHP_SAPI !== 'cli') { exit(1); }
$app = require dirname(__DIR__) . '/app/bootstrap.php';
$cmd = $argv[1] ?? '';
$pos = array_values(array_filter(array_slice($argv, 2), static fn ($a) => !str_starts_with($a, '--')));
$opt = [];
foreach (array_slice($argv, 2) as $a) {
    if (preg_match('/^--([a-z-]+)=(.*)$/s', $a, $m)) { $opt[$m[1]] = $m[2]; }
}
$out = static function (array $r): void { echo json_encode($r, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE), "\n"; };
try {
    $pdo = Db::connect($app->config['db']);
    $needDb = static function () use ($opt, $app): void {
        if (($opt['confirm-db'] ?? '') !== $app->config['db']['name']) {
            fwrite(STDERR, "Refusing: pass --confirm-db=" . $app->config['db']['name'] . " to confirm which database this writes to.\n");
            exit(2);
        }
    };
    switch ($cmd) {
        case 'plan':
            $m = Manifest::load($pos[0] ?? '');
            $out(['export_dir' => $m->dir, 'exported_at' => $m->exportedAt, 'fixture' => $m->fixture, 'tables' => $m->tables,
                'will_import' => array_values(array_intersect(Manifest::SUPPORTED, array_keys($m->tables))), 'NOT_imported' => $m->unsupported(),
                'missing_from_export' => array_values(array_diff(Manifest::SUPPORTED, array_keys($m->tables))), 'manifest_problems' => $m->verify()]);
            break;
        case 'dry-run':
            $out((new Importer($pdo))->run(Manifest::load($pos[0] ?? ''), 'dry-run'));
            break;
        case 'import':
            $needDb();
            $imp = new Importer($pdo);
            $out($imp->run(Manifest::load($pos[0] ?? ''), 'import'));
            break;
        case 'reconcile':
            $out((new Reconciler($pdo))->reconcile(Manifest::load($pos[0] ?? ''), $opt['run'] ?? ''));
            break;
        case 'rollback':
            $needDb();
            $out((new Importer($pdo))->rollback($opt['run'] ?? ''));
            break;
        case 'waive':
            if (($opt['reason'] ?? '') === '' || ($opt['table'] ?? '') === '') { fwrite(STDERR, "--table and --reason are required.\n"); exit(2); }
            $st = $pdo->prepare('UPDATE migration_rejects SET waived = 1 WHERE run_id = ? AND source_table = ?');
            $st->execute([$opt['run'] ?? '', $opt['table']]);
            $out(['waived_rows' => $st->rowCount(), 'reason' => $opt['reason']]);
            break;
        default:
            fwrite(STDERR, "Usage: data-migrate.php plan|dry-run|import|reconcile|rollback|waive …\n");
            exit(2);
    }
} catch (Throwable $e) {
    fwrite(STDERR, 'Failed: ' . $e->getMessage() . "\n");
    exit(1);
}
