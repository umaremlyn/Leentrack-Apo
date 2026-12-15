<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

/** What the mappers need to know about rows already imported in this run (ids only, never PII beyond the e-mail key). */
final class Context
{
    /** @var array<string,string> user id => lower-cased e-mail */
    public array $users = [];
    /** @var array<string,string> lower-cased e-mail => user id */
    public array $emails = [];
    /** @var array<string,array{full_name:?string,currency:?string,business_type:?string,address:?string,avatar:?string}> */
    public array $profiles = [];
    /** @var array<string,array{owner:string,currency:string,tax_rate:string}> */
    public array $businesses = [];
    /** @var array<string,string> business id => default location id */
    public array $defaultLocation = [];
    /** @var array<string,array<string,string>> table => id => business id (locations, categories, customer_groups, customers, suppliers, expense_categories, sales, staff) */
    public array $owned = [];
    /** @var array<string,array{business:string,name:string,type:string}> */
    public array $products = [];
    /** @var array<string,true> "business|receipt" */
    public array $receipts = [];
    /** @var array<string,true> "business|lower(email)" members already created */
    public array $memberEmails = [];
    /** @var array<string,true> "business|user" members already created */
    public array $memberUsers = [];
    /** @var list<array{table:string,id:?string,code:string,detail:string}> */
    public array $warnings = [];
    /** @var array<string,int> rows skipped by design (not rejects), keyed by "table:reason" */
    public array $skipped = [];

    public function warn(string $table, ?string $id, string $code, string $detail = ''): void
    {
        $this->warnings[] = ['table' => $table, 'id' => $id, 'code' => $code, 'detail' => $detail];
    }

    public function skip(string $table, string $reason): void
    {
        $k = "$table:$reason";
        $this->skipped[$k] = ($this->skipped[$k] ?? 0) + 1;
    }

    public function businessOf(string $table, ?string $id): ?string
    {
        return $id === null ? null : ($this->owned[$table][$id] ?? null);
    }
}
