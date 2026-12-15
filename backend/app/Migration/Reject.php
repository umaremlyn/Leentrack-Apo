<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

/** A source row that cannot be imported. The importer quarantines it with this reason (never drops it silently). */
final class Reject extends \RuntimeException
{
}
