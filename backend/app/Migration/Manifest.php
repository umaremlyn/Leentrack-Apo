<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

/**
 * manifest.json produced next to the export:
 *   {"exported_at":"…","tables":{"sales":{"file":"sales.ndjson","rows":123,"sha256":"…"}, …}}
 * Counts and hashes are what the owner's export says it contains; the reconciliation compares against them.
 */
final class Manifest
{
    /** Tables this tool can import, in dependency order. Anything else in a manifest is reported as NOT imported. */
    public const SUPPORTED = [
        'auth_users', 'profiles', 'businesses', 'staff', 'locations', 'categories', 'customer_groups', 'customers',
        'suppliers', 'expense_categories', 'products', 'sales', 'sale_items', 'debt_repayments', 'expenses',
        'loyalty_settings', 'business_branding', 'loyalty_ledger', 'sale_edits', 'purchase_orders', 'purchase_order_items',
        'location_transfers', 'transfer_items', 'billing_history',
    ];

    /** @param array<string,array{file:string,rows:int,sha256:string}> $tables */
    private function __construct(public readonly string $dir, public readonly string $exportedAt, public readonly array $tables, public readonly string $sha, public readonly bool $fixture = false)
    {
    }

    public static function load(string $dir): self
    {
        $path = rtrim($dir, '/') . '/manifest.json';
        $raw = is_file($path) ? file_get_contents($path) : false;
        if ($raw === false) {
            throw new \RuntimeException("No manifest.json in $dir");
        }
        $j = json_decode($raw, true);
        if (!is_array($j) || !isset($j['tables']) || !is_array($j['tables'])) {
            throw new \RuntimeException('manifest.json is not valid (missing "tables").');
        }
        $tables = [];
        foreach ($j['tables'] as $name => $t) {
            if (!is_string($name) || !is_array($t) || !isset($t['file'])) {
                throw new \RuntimeException("manifest.json: bad entry for table '" . (string) $name . "'.");
            }
            $f = basename((string) $t['file']);   // never follow a path out of the export folder
            $tables[$name] = ['file' => $f, 'rows' => (int) ($t['rows'] ?? -1), 'sha256' => strtolower((string) ($t['sha256'] ?? ''))];
        }
        return new self(rtrim($dir, '/'), (string) ($j['exported_at'] ?? ''), $tables, hash('sha256', $raw), ($j['fixture'] ?? false) === true);
    }

    public function path(string $table): string
    {
        return $this->dir . '/' . $this->tables[$table]['file'];
    }

    public function has(string $table): bool
    {
        return isset($this->tables[$table]);
    }

    /** @return list<string> tables present in the manifest that this tool cannot import */
    public function unsupported(): array
    {
        return array_values(array_diff(array_keys($this->tables), self::SUPPORTED));
    }

    /** @return list<string> problems found checking every file against the manifest (missing file, wrong hash, wrong row count) */
    public function verify(): array
    {
        $problems = [];
        foreach ($this->tables as $name => $t) {
            $p = $this->path($name);
            if (!is_file($p)) {
                $problems[] = "$name: file {$t['file']} is missing";
                continue;
            }
            if ($t['sha256'] !== '' && hash_file('sha256', $p) !== $t['sha256']) {
                $problems[] = "$name: file hash does not match the manifest (file changed after export?)";
            }
            if ($t['rows'] >= 0) {
                $n = 0;
                foreach (Reader::rows($p) as $_) {
                    $n++;
                }
                if ($n !== $t['rows']) {
                    $problems[] = "$name: manifest says {$t['rows']} rows, file has $n";
                }
            }
        }
        return $problems;
    }
}
