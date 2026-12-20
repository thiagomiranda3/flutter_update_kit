"""Retry only observed Android dependency throttling or pre-test DDS startup."""
import subprocess
import sys
import time


def attempt(command):
    started = limited = dds = False
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
        for line in child.stdout:
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
            started |= (b"store channel belongs" in line or b"signed data renders" in line
                        or b" +1:" in line or b"Exception caught by" in line)
            limited |= (b"https://repo.maven.apache.org/maven2/" in line and
                        b"Received status code 429" in line)
            dds |= b"Failed to start Dart Development Service" in line
        return child.wait(), started, limited, dds


def run(command):
    for index in range(3):
        status, started, limited, dds = attempt(command)
        if status == 0 or started or index == 2:
            return status
        if limited:
            delay = (60, 180)[index]
            print(f"Maven Central rate limited the build. Waiting {delay} seconds.", flush=True)
            time.sleep(delay)
        elif dds and index == 0:
            print("Retrying the initial DDS connection once.", flush=True)
        else:
            return status


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:]))
