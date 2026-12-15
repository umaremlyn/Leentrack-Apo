<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

/** Streams an owner-produced NDJSON export (one JSON object per line). Read-only; never loads a whole file. */
final class Reader
{
    /** @return \Generator<int,array<string,mixed>> line number => row; a malformed line yields ['__invalid_json' => message] */
    public static function rows(string $path): \Generator
    {
        $h = fopen($path, 'rb');
        if ($h === false) {
            throw new \RuntimeException("Cannot open export file: $path");
        }
        try {
            $n = 0;
            while (($line = fgets($h)) !== false) {
                $n++;
                $line = trim($line);
                if ($line === '') {
                    continue;
                }
                $row = json_decode($line, true);
                yield $n => is_array($row) && !array_is_list($row) ? $row : ['__invalid_json' => json_last_error_msg() ?: 'not an object'];
            }
        } finally {
            fclose($h);
        }
    }
}
