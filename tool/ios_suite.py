"""Bound the post-build iOS simulator connection phase in mobile CI."""
import os
import selectors
import signal
import subprocess
import sys
import time


def _stop_session(process):
    # Only stop the test session we created, never the runner's shell.
    try:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=10)
    except ProcessLookupError:
        process.wait(timeout=10)


def attempt(command, connect_seconds=180):
    """Return None only for a pre-test connection failure. Keep real exit codes."""
    deadline = None
    started = disconnected = failed = False
    tail = b""
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          start_new_session=True) as proc, selectors.DefaultSelector() as events:
        events.register(proc.stdout, selectors.EVENT_READ)
        try:
            while True:
                wait = None if deadline is None else max(0, deadline - time.monotonic())
                if not events.select(wait):
                    _stop_session(proc)
                    return 1 if failed else None
                chunk = os.read(proc.stdout.fileno(), 32768)
                if not chunk:
                    break
                sys.stdout.buffer.write(chunk)
                sys.stdout.buffer.flush()
                data = tail + chunk
                started |= (b"store channel belongs" in data or b"signed data renders" in data
                            or b" +1:" in data)
                failed |= b"Exception caught by" in data or b" [E]" in data
                disconnected |= b"Error waiting for a debug connection:" in data
                if started:
                    deadline = None
                elif deadline is None and b"Xcode build done." in data:
                    deadline = time.monotonic() + connect_seconds
                tail = data[-256:]
            status = proc.wait(timeout=15)
            if status and not started and disconnected:
                return None
            return status
        finally:
            if proc.poll() is None:
                _stop_session(proc)


def run(device):
    command = ["dart", "pub", "global", "run", "fvm:main", "flutter", "test",
               "--no-pub", "-d", device, "integration_test/mobile_test.dart", "-r", "expanded"]
    result = attempt(command)
    if result is not None:
        return result
    print("Simulator connection failed before the first test. Rebooting once.", flush=True)
    for action in [["shutdown", device], ["boot", device], ["bootstatus", device, "-b"]]:
        subprocess.run(["xcrun", "simctl", *action], timeout=180, check=True)
    result = attempt(command)
    return 1 if result is None else result


if __name__ == "__main__":
    sys.exit(run(sys.argv[1]))
