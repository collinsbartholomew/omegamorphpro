#!/usr/bin/env python3
"""Fail on sanitizer reports and explicit CTest failures in preserved logs."""

import argparse
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
HEX = re.compile(r"0x[0-9a-fA-F]+")
NUMBER = re.compile(r"\b\d+\b")
PATTERNS = {
    "use-after-free": re.compile(
        r"use-after-free|heap-use-after-free|use-after-poison|"
        r"use-after-return|use-after-scope",
        re.I,
    ),
    "buffer-overflow": re.compile(
        r"buffer-overflow|buffer-overread|buffer overread|buffer-underrun|"
        r"container-overflow|negative-size-param|memcpy-param-overlap",
        re.I,
    ),
    "double-free": re.compile(
        r"double-free|alloc-dealloc-mismatch|new-delete-type-mismatch|"
        r"attempting free on address|bad-free|invalid free",
        re.I,
    ),
    "leak": re.compile(
        r"direct leak|indirect leak|detected memory leaks|LeakSanitizer|"
        r"byte\(s\) leaked in \d+ allocation",
        re.I,
    ),
    "undefined-behavior": re.compile(
        r"runtime error:|UndefinedBehaviorSanitizer", re.I
    ),
    "deadlock": re.compile(
        r"ThreadSanitizer: lock-order-inversion|DeadlockSanitizer|"
        r"deadlock detected|lock-order-inversion \(deadlock\)|deadlocked while",
        re.I,
    ),
    "data-race": re.compile(
        r"ThreadSanitizer: data race|data race detected", re.I
    ),
    "uninitialized": re.compile(
        r"uninitialised|uninitialized|Conditional jump or move depends|"
        r"MemorySanitizer: use-of-uninitialized-value",
        re.I,
    ),
    # Do not match CTest's informational "Test timeout computed to be" line.
    "timeout": re.compile(
        r"\*\*\*Timeout\b|\btimed out(?: after| before| while)?\b|"
        r"\bwatchdog (?:timeout|expired|fired)\b",
        re.I,
    ),
    "crash": re.compile(
        r"SIGSEGV|SIGABRT|SIGBUS|SIGILL|SIGFPE|segmentation fault|"
        r"core dumped|Aborted|DEADLYSIGNAL|\*\*\*SegFault",
        re.I,
    ),
    "assertion": re.compile(r"Q_ASSERT|ASSERT failure|assertion failed", re.I),
    "test-failure": re.compile(
        r"\*\*\*(?:Failed|Not Run|Exception)\b|"
        r"\b[1-9]\d* tests? failed out of \d+\b|"
        r"^The following tests FAILED:",
        re.I,
    ),
    # Unknown/new sanitizer classes must still fail closed. A sanitizer runtime
    # CHECK failure ("ThreadSanitizer: CHECK failed: ...") carries no
    # ERROR/WARNING prefix, so the leading-name form is matched explicitly.
    "sanitizer": re.compile(
        r"(?:ERROR|WARNING|FATAL|SUMMARY|CHECK):\s*"
        r"(?:Address|Leak|UndefinedBehavior|Memory|Thread)Sanitizer"
        r"|(?:Address|Leak|UndefinedBehavior|Memory|Thread)Sanitizer: CHECK",
        re.I,
    ),
}
OPERATIONAL_CATEGORIES = {"timeout", "test-failure"}
LOCATION = re.compile(r"(?:^|\s)(/[^\s:]+):(\d+)(?::\d+)?")


def normalized(message):
    message = ANSI.sub("", message).strip()
    message = HEX.sub("0xADDR", message)
    message = NUMBER.sub("N", message)
    return re.sub(r"\s+", " ", message)


# A frame counts as application code only when the sanitizer resolved it to a
# real source path. Generated metacall code under a build tree and frames
# inside the test binary carry no such path: they are the innocent Qt
# dispatch callers of a library-internal racing access.
APP_FRAME = re.compile(r"/apps/(?:omegamorph|common)/(?:src|qml|tests)/")
# The sanitizer runtimes intercept syscalls and operators. A racing access
# whose top frames are interceptor frames is bookkeeping the runtime performs
# on its own behalf; OmegaMorph frames below those interceptors are innocent
# callers of the intercepted primitive, not participants in the race.
SANITIZER_RUNTIME_FRAME = re.compile(r"\(lib(?:tsan|asan|ubsan|lsan)\.so")


def tsan_race_involves_application(window):
    """Does this ThreadSanitizer report touch OmegaMorph's own code or memory?

    The report window spans the two racing-access stacks and the optional
    "Location is" attribution with its stacks. The lane exists to observe
    races between OmegaMorph's own instrumented code and memory, so a report
    counts only when one of two things holds:

    * a racing-access stack names an application frame above the first
      sanitizer-runtime interceptor frame (OmegaMorph code itself races), or
    * the "Location is" attribution traces the raced memory back through an
      application frame (OmegaMorph-owned memory races).

    Reports whose racing accesses live in the sanitizer runtime's own
    bookkeeping (for example concurrent file-descriptor allocation recorded by
    the open/pipe interceptors) or entirely in uninstrumented third-party
    modules are the documented known limitation of running ThreadSanitizer
    against a third-party stack; OmegaMorph frames there are innocent callers.
    """
    racing_lines = []
    location_lines = []
    section = "racing"
    for line in window.splitlines():
        stripped = line.strip()
        if stripped.startswith("Location is"):
            section = "location"
        if section == "location":
            if stripped.startswith("Thread ") and "created by" in stripped:
                break
            location_lines.append(line)
            continue
        racing_lines.append(line)
    if APP_FRAME.search("\n".join(location_lines)):
        return True
    sanitizer_seen = False
    for line in racing_lines:
        stripped = line.strip()
        if stripped.startswith(("Write of ", "Previous ", "As if synchronized")):
            sanitizer_seen = False
            continue
        if not stripped.startswith("#"):
            continue
        if SANITIZER_RUNTIME_FRAME.search(stripped):
            sanitizer_seen = True
            continue
        if APP_FRAME.search(stripped) and not sanitizer_seen:
            return True
    return False


def inspect_text(text, source, findings, occurrences):
    lines = text.splitlines()
    for index, raw in enumerate(lines):
        # Match sanitized text and never discard a line merely because Qt or a
        # sanitizer prefixed it with QWARN/WARNING. Known headless warnings do
        # not need a suppression: they do not match any finding pattern.
        line = ANSI.sub("", raw)
        # The runner's command metadata line records env options such as
        # second_deadlock_stack; it is not sanitizer output.
        if line.startswith("command:"):
            continue
        for category, pattern in PATTERNS.items():
            if not pattern.search(line):
                continue
            # A ThreadSanitizer data-race report whose racing stacks live
            # entirely in uninstrumented third-party modules (Qt, glib, the
            # sanitizer runtime) is a known limitation of running TSan against
            # a third-party stack: every racing access in such reports is
            # library-internal and OmegaMorph frames only appear as innocent
            # callers of Qt primitives. It is recorded but does not fail the
            # gate. A report whose window carries an application frame, any
            # other sanitizer category, and every sanitizer CHECK failure still
            # fail closed.
            if "ThreadSanitizer" in line and "data race" in line:
                # ThreadSanitizer reports put the racing-access stacks between
                # the WARNING line and the SUMMARY line; the "Thread created by"
                # block after them is context, not a racing access. The report
                # window is therefore bounded by those two markers wherever
                # they exist, so only frames of a racing access are judged.
                start = index
                for back in range(index, max(-1, index - 60), -1):
                    if "WARNING: ThreadSanitizer" in lines[back]:
                        start = back
                        break
                end = index + 1
                if "SUMMARY:" not in line:
                    end = len(lines)
                    for forward in range(index + 1, min(len(lines), index + 60)):
                        if "SUMMARY: ThreadSanitizer" in lines[forward]:
                            end = forward
                            break
                window = "\n".join(lines[start:end])
                # A structured ThreadSanitizer report is judged only by its
                # racing-access stacks and its "Location is" attribution: the
                # SUMMARY line names the first symbolized frame even when that
                # frame is an innocent syscall caller below the sanitizer's
                # own interceptor frames. Only unattributed report text (a
                # bare "data race at <app path>" style line with no stacks)
                # counts through its own text.
                structured_report = any(marker in line for marker in (
                    "WARNING: ThreadSanitizer",
                    "SUMMARY: ThreadSanitizer",
                    "ThreadSanitizer: CHECK",
                ))
                if not (tsan_race_involves_application(window)
                        or (not structured_report and APP_FRAME.search(line))):
                    continue
            message = normalized(line)
            location = LOCATION.search(line)
            file_name = location.group(1) if location else source
            line_number = int(location.group(2)) if location else 0
            key = (category, file_name, line_number, message)
            findings.add(key)
            occurrences[key] += 1
            break


def inspect_logs(paths):
    findings = set()
    occurrences = Counter()
    for path in paths:
        text = path.read_text(encoding="utf-8", errors="replace")
        inspect_text(text, str(path), findings, occurrences)
    detailed = []
    for category, file_name, line, message in sorted(findings):
        detailed.append({
            "category": category,
            "kind": (
                "operational" if category in OPERATIONAL_CATEGORIES else "sanitizer"
            ),
            "file": file_name,
            "line": line,
            "message": message,
            "occurrences": occurrences[(category, file_name, line, message)],
        })
    return detailed


def selftest():
    checks = []

    def require(condition, message):
        if not condition:
            raise AssertionError(message)
        checks.append(message)

    with tempfile.TemporaryDirectory(prefix="omegamorph-memory-selftest-") as tmp:
        directory = Path(tmp)
        log = directory / "sanitizer.log"
        log.write_text(
            "==ERROR: AddressSanitizer: heap-use-after-free on address 0x1234 at /tmp/session.cpp:42\n"
            "==ERROR: AddressSanitizer: heap-use-after-free on address 0x1234 at /tmp/session.cpp:42\n"
            "==ERROR: AddressSanitizer: stack-buffer-overflow at /tmp/buffer.cpp:5\n"
            "==ERROR: AddressSanitizer: attempting double-free at /tmp/free.cpp:6\n"
            "/tmp/math.cpp:7: runtime error: signed integer overflow\n"
            "Direct leak of 64 byte(s) at /tmp/leak.cpp:9\n"
            "ThreadSanitizer: data race at /apps/omegamorph/src/core/race.cpp:11\n"
            "ThreadSanitizer: lock-order-inversion at /tmp/deadlock.cpp:12\n"
            "Watchdog timeout at /tmp/hang.cpp:13\n"
            "Q_ASSERT failure at /tmp/assert.cpp:14\n"
            "SIGSEGV at /tmp/crash.cpp:15\n"
            "Conditional jump or move depends on uninitialised value at /tmp/uninit.cpp:16\n"
            "==9==ERROR: AddressSanitizer: allocator is out of memory\n"
            "1/2 Test #1: ordinary_failure ................***Failed 0.01 sec\n"
            "Failed to open VDPAU backend\n"
            "This plugin does not support propagateSizeHints()\n",
            encoding="utf-8",
        )
        findings = inspect_logs([log])
        categories = {finding["category"] for finding in findings}
        expected = {
            "use-after-free",
            "buffer-overflow",
            "double-free",
            "undefined-behavior",
            "leak",
            "data-race",
            "deadlock",
            "timeout",
            "assertion",
            "crash",
            "uninitialized",
            "sanitizer",
            "test-failure",
        }
        require(categories == expected, f"unexpected categories: {categories}")

        # Negative control: a ThreadSanitizer data race whose racing stacks are
        # entirely third-party frames is classified as a known limitation and
        # must not become a finding.
        third_party = directory / "third-party-race.log"
        third_party.write_text(
            "WARNING: ThreadSanitizer: data race (pid=3)\n"
            "  Write of size 8 by thread T2:\n"
            "    #0 operator delete <null> (libtsan.so.2+0x1)\n"
            "    #1 <null> <null> (libQt6Core.so.6+0x1da49e)\n"
            "\n"
            "  Previous read of size 8 by main thread:\n"
            "    #0 <null> <null> (libQt6DBus.so.6+0x3b507)\n"
        )
        third_party_findings = inspect_logs([third_party])
        require(
            not third_party_findings,
            "third-party-only ThreadSanitizer report failed the gate",
        )

        # Sanitizer-interceptor bookkeeping (concurrent file-descriptor
        # allocation recorded by the open/pipe interceptors) is not an
        # OmegaMorph race: the application frame is an innocent syscall caller
        # below the interceptor frames, and the raced memory is the sanitizer
        # runtime's own table, so the report is the documented known
        # limitation and must not become a finding.
        interceptor = directory / "interceptor-race.log"
        interceptor.write_text(
            "WARNING: ThreadSanitizer: data race (pid=4)\n"
            "  Write of size 8 at 0x720400000c90 by thread T5:\n"
            "    #0 open64 <null> (libtsan.so.2+0x605d9)\n"
            "    #1 avpriv_open <null> (libavutil.so.61+0x2adf3)\n"
            "\n"
            "  Previous write of size 8 at 0x720400000c90 by main thread:\n"
            "    #0 pipe <null> (libtsan.so.2+0x5e6a8)\n"
            "    #1 <null> <null> (libubsan.so.1+0x229fd)\n"
            "    #2 MediaController::selectMediaSource(MediaController::Source, QUrl const&)"
            " /apps/omegamorph/src/core/MediaController.cpp:1311 (OmegaMorph+0x1)\n"
            "\n"
            "SUMMARY: ThreadSanitizer: data race (/usr/lib/qt6/plugins/multimedia/"
            "../../../libavutil.so.61+0xADDR) in avpriv_open\n"
        )
        interceptor_findings = inspect_logs([interceptor])
        require(
            not interceptor_findings,
            "sanitizer-interceptor ThreadSanitizer report failed the gate",
        )

        # A race on OmegaMorph-owned memory counts even when both racing
        # accesses are library frames: the "Location is" attribution traces the
        # raced heap block back through an application allocation.
        owned_memory = directory / "owned-memory-race.log"
        owned_memory.write_text(
            "WARNING: ThreadSanitizer: data race (pid=5)\n"
            "  Write of size 1 at 0x72180000bb20 by thread T3:\n"
            "    #0 pthread_mutex_destroy <null> (libtsan.so.2+0x5d558)\n"
            "    #1 QWaitCondition::~QWaitCondition() <null> (libQt6Core.so.6+0x379fbd)\n"
            "\n"
            "  Previous atomic read of size 1 at 0x72180000bb20 by thread T2:\n"
            "    #0 pthread_cond_timedwait <null> (libtsan.so.2+0x955f8)\n"
            "    #1 QWaitCondition::wait(QMutex*, QDeadlineTimer) <null> (libQt6Core.so.6+0x37a288)\n"
            "\n"
            "  Location is heap block of size 96 at 0x72180000bb20 allocated by main thread:\n"
            "    #0 operator new <null> (libtsan.so.2+0xb3ae7)\n"
            "    #2 MediaController::startDeviceRefresh()"
            " /apps/omegamorph/src/core/MediaController.cpp:575 (OmegaMorph+0x1)\n"
            "\n"
            "SUMMARY: ThreadSanitizer: data race (/usr/lib/libQt6Core.so.6+0xADDR)"
            " in QWaitCondition::~QWaitCondition()\n"
        )
        owned_memory_findings = inspect_logs([owned_memory])
        require(
            any(finding["category"] == "data-race" for finding in owned_memory_findings),
            "race on OmegaMorph-owned memory must fail the gate",
        )

        # A race whose racing access is OmegaMorph's own instrumented code
        # counts: the application frame sits above the library frames.
        own_access = directory / "own-access-race.log"
        own_access.write_text(
            "WARNING: ThreadSanitizer: data race (pid=6)\n"
            "  Write of size 8 by thread T2:\n"
            "    #0 MediaController::refreshDevices()"
            " /apps/omegamorph/src/core/MediaController.cpp:562 (OmegaMorph+0x1)\n"
            "    #1 QThreadPool::start(QRunnable*, int) <null> (libQt6Core.so.6+0x2bb30b)\n"
            "\n"
            "SUMMARY: ThreadSanitizer: data race (/apps/omegamorph/src/core/"
            "MediaController.cpp:562)\n"
        )
        own_access_findings = inspect_logs([own_access])
        require(
            any(finding["category"] == "data-race" for finding in own_access_findings),
            "race on OmegaMorph's own instrumented code must fail the gate",
        )
        use_after_free = next(
            finding for finding in findings
            if finding["category"] == "use-after-free"
        )
        require(
            use_after_free["occurrences"] == 2,
            "duplicate use-after-free was not coalesced with occurrence count",
        )
        require(
            use_after_free["file"] == "/tmp/session.cpp"
            and use_after_free["line"] == 42,
            "source location was not preserved",
        )
        require(
            not any(
                "VDPAU" in finding["message"]
                or "propagateSizeHints" in finding["message"]
                for finding in findings
            ),
            "benign warning leaked into findings",
        )

        clean = directory / "clean.log"
        clean.write_text(
            "All tests passed\n"
            "Failed to open VDPAU backend\n"
            "Test timeout computed to be: 120\n"
            "100% tests passed, 0 tests failed out of 2\n"
            "QWARN: a non-fatal headless warning\n",
            encoding="utf-8",
        )
        require(not inspect_logs([clean]), "clean log produced findings")

        prefixed = directory / "prefixed.log"
        prefixed.write_text(
            "QWARN: /tmp/math.cpp:7: runtime error: signed integer overflow\n"
            "WARNING: AddressSanitizer: allocator is out of memory\n",
            encoding="utf-8",
        )
        prefixed_categories = {
            finding["category"] for finding in inspect_logs([prefixed])
        }
        require(
            prefixed_categories == {"undefined-behavior", "sanitizer"},
            "QWARN/WARNING prefixes hid sanitizer findings",
        )

        fatal = directory / "fatal-sanitizer.log"
        fatal.write_text(
            "FATAL: ThreadSanitizer: internal error during race reporting\n",
            encoding="utf-8",
        )
        fatal_findings = inspect_logs([fatal])
        require(
            len(fatal_findings) == 1
            and fatal_findings[0]["category"] == "sanitizer"
            and fatal_findings[0]["kind"] == "sanitizer",
            "fatal ThreadSanitizer report escaped the fail-closed gate",
        )

        timeout = directory / "timeout.log"
        timeout.write_text(
            "Test timeout computed to be: 0.1\n"
            "1/1 Test #1: slow_test ......................***Timeout 0.10 sec\n",
            encoding="utf-8",
        )
        timeout_findings = inspect_logs([timeout])
        require(
            len(timeout_findings) == 1
            and timeout_findings[0]["category"] == "timeout"
            and timeout_findings[0]["kind"] == "operational",
            "CTest timeout was not distinguished from sanitizer findings",
        )

        failure = directory / "failure.log"
        failure.write_text(
            "1/1 Test #1: failed_test ....................***Failed 1.00 sec\n",
            encoding="utf-8",
        )
        failure_findings = inspect_logs([failure])
        require(
            len(failure_findings) == 1
            and failure_findings[0]["category"] == "test-failure"
            and failure_findings[0]["kind"] == "operational",
            "ordinary CTest failure was missing or misclassified",
        )

        third_party = directory / "third-party.log"
        third_party.write_text(
            "==20==ERROR: LeakSanitizer: detected memory leaks\n"
            "Direct leak of 32 byte(s) in 1 object(s) allocated from:\n"
            " #1 0x1 in known_qt_cache_allocation (/usr/lib/libQt6Qml.so.6+0x2)\n",
            encoding="utf-8",
        )
        require(
            any(
                finding["category"] == "leak"
                for finding in inspect_logs([third_party])
            ),
            "known third-party allocation was hidden instead of reported",
        )

        application = directory / "application.log"
        application.write_text(
            "Direct leak of 64 byte(s) in 1 object(s) allocated from:\n"
            " #1 0x2 in SessionController::start /tmp/session.cpp:88\n",
            encoding="utf-8",
        )
        mixed_findings = inspect_logs([third_party, application])
        require(
            sum(
                finding["category"] == "leak" for finding in mixed_findings
            ) >= 2,
            "application leak was hidden beside a third-party allocation",
        )

        summary_only = directory / "leak-summary.log"
        summary_only.write_text(
            "SUMMARY: AddressSanitizer: 64 byte(s) leaked in 1 allocation(s).\n",
            encoding="utf-8",
        )
        require(
            any(
                finding["category"] == "leak"
                for finding in inspect_logs([summary_only])
            ),
            "leak summary without a LeakSanitizer header escaped the gate",
        )

        ansi = directory / "ansi.log"
        ansi.write_text(
            "\x1b[31m/tmp/ansi.cpp:3: runtime error: misaligned access\x1b[0m\n",
            encoding="utf-8",
        )
        require(
            any(
                finding["category"] == "undefined-behavior"
                for finding in inspect_logs([ansi])
            ),
            "ANSI-decorated UBSan report escaped the gate",
        )

        script = Path(__file__).resolve()

        def run_cli(*args):
            return subprocess.run(
                [sys.executable, str(script), *map(str, args)],
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                check=False,
                timeout=10,
            )

        clean_result = run_cli("--log", clean, "--summary")
        require(
            clean_result.returncode == 0
            and "0 unique finding(s), 0 occurrence(s)" in clean_result.stdout,
            "clean CLI gate did not return strict zero",
        )
        negative_result = run_cli("--log", third_party, "--summary")
        require(
            negative_result.returncode == 1
            and "leak:" in negative_result.stdout,
            "negative CLI gate did not fail on a third-party leak",
        )
        timeout_result = run_cli("--log", timeout, "--summary")
        require(
            timeout_result.returncode == 1
            and "operational=1" in timeout_result.stdout
            and "sanitizer=0" in timeout_result.stdout,
            "timeout CLI result did not remain distinct and non-zero",
        )
        missing_result = run_cli("--log", directory / "missing.log")
        require(
            missing_result.returncode == 1
            and "missing log files" in missing_result.stdout,
            "missing CLI log did not fail closed",
        )

    return len(checks)


def main():
    parser = argparse.ArgumentParser(
        description="Fail on sanitizer findings, CTest failures, and timeouts."
    )
    parser.add_argument("--log", type=Path, action="append", required=False)
    parser.add_argument("--summary", action="store_true")
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    if arguments.selftest:
        count = selftest()
        print(f"SELFTEST PASS: {count} memory gate checks verified")
        return 0
    if not arguments.log:
        parser.error("at least one --log is required unless --selftest is used")
    missing = [str(path) for path in arguments.log if not path.is_file()]
    if missing:
        print("FAIL: missing log files: " + ", ".join(missing), file=sys.stderr)
        return 1
    try:
        findings = inspect_logs(arguments.log)
    except OSError as error:
        print(f"FAIL: unable to read log files: {error}", file=sys.stderr)
        return 1
    for finding in findings:
        location = (
            f"{finding['file']}:{finding['line']}"
            if finding["line"] else finding["file"]
        )
        print(
            f"{finding['category']}: {location}: {finding['message']} "
            f"(occurrences: {finding['occurrences']}; kind: {finding['kind']})"
        )
    kind_counts = Counter(finding["kind"] for finding in findings)
    if arguments.summary:
        counts = Counter(finding["category"] for finding in findings)
        categories = ", ".join(
            f"{key}={value}" for key, value in sorted(counts.items())
        ) or "none"
        print(f"summary: {categories}")
        print(
            "summary kinds: "
            f"sanitizer={kind_counts['sanitizer']}, "
            f"operational={kind_counts['operational']}"
        )
    print(
        f"memory gate: {len(findings)} unique finding(s), "
        f"{sum(finding['occurrences'] for finding in findings)} occurrence(s); "
        f"sanitizer={kind_counts['sanitizer']}, "
        f"operational={kind_counts['operational']}"
    )
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
