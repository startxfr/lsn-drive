"""Analyse again the file items that the malware scanner left without a verdict."""

import logging

from django.core.management.base import BaseCommand

from lasuite.malware_detection import malware_detection

from core.models import Item, ItemTypeChoices, ItemUploadStateChoices

logger = logging.getLogger(__name__)

# The error codes of an analysis that gave no verdict, set by django-lasuite: 9100 when the
# scanner stayed unreachable after the submission retries (MAX_RETRIES_SUBMIT), 5000 when
# the scanner accepted the file and then failed to scan it (SCAN_ERROR_CODE).
NO_VERDICT_ERROR_CODES = (9100, 5000)


class Command(BaseCommand):
    """
    Submit again to the malware scanner the file items left suspicious because the
    scanner gave no verdict.

    The malware detection callback marks such an item suspicious and keeps the error of
    the analysis in its malware_detection_info. Only the errors that say "no verdict" are
    taken: an item that the scanner found infected, or could not fully scan, keeps its
    state. Submitting an item whose analysis is still pending or running creates no
    second analysis, so a run can overlap another one. A "safe" verdict then makes the
    item ready.
    """

    help = (
        "Analyse again the file items left suspicious because the malware scanner gave no "
        f"verdict (error codes {', '.join(str(c) for c in NO_VERDICT_ERROR_CODES)})."
    )

    def add_arguments(self, parser):
        parser.add_argument(
            "--dry-run",
            action="store_true",
            help="List the items that would be analysed again, and submit nothing.",
        )

    def handle(self, *args, **options):
        """Submit again every suspicious file item whose analysis gave no verdict."""
        dry_run = options["dry_run"]
        submitted = missing = 0
        items = Item.objects.filter(
            type=ItemTypeChoices.FILE,
            upload_state=ItemUploadStateChoices.SUSPICIOUS,
            malware_detection_info__error_code__in=NO_VERDICT_ERROR_CODES,
        ).order_by("created_at")
        for item in items.iterator():
            error_code = (item.malware_detection_info or {}).get("error_code")
            self.stdout.write(
                f"{'Would analyse' if dry_run else 'Analysing'} again {item.file_key} "
                f"(item {item.id}, error code {error_code})"
            )
            if dry_run:
                submitted += 1
                continue
            try:
                malware_detection.analyse_file(item.file_key, item_id=item.id)
            except FileNotFoundError:
                missing += 1
                self.stdout.write(
                    f"File missing: {item.file_key} (item {item.id}) is left as it is."
                )
                continue
            submitted += 1

        logger.info(
            "Suspicious items analysed again: %d, file missing: %d (dry run: %s)",
            submitted,
            missing,
            dry_run,
        )
        self.stdout.write(
            f"{submitted} item(s) {'to analyse again' if dry_run else 'submitted again'}, "
            f"{missing} with a missing file."
        )
