# Full package and private runtime

On 20 December 2026, two clean macOS release app directories used the
same Flutter 3.50.3 SDK, Xcode 27.2, machine and stalled custom driver.
The full package built first. The runtime export excluded the publisher,
compiler, evaluator and AOT builder. Both apps used the same setup API.
The process printed a marker **after rasterizing the first frame** while
the check remained pending, flushed stdout and exited.

| Profile | Resolved dependencies | Build seconds | Bundle bytes | App code bytes | Median launch through exit |
|---|---:|---:|---:|---:|---:|
| Full | 65 | 33.90 | 38,722,441 | 3,559,216 | 260.9 ms |
| Private runtime | 23 | 27.99 | 38,333,792 | 3,542,800 | 266.1 ms |

The seven launches in order took 393.0, 226.2, 256.9, 260.9, 266.5,
301.3 and 248.5 ms for the full package, and 299.2, 264.1, 249.8,
202.3, 268.3, 273.7 and 266.1 ms for the runtime. The process timings
include shutdown. Package resolution was excluded from build time.
Each profile had one build, shared SDK caches and a warm OS cache.
These figures support the smaller dependency graph. They provide little
evidence of a startup benefit or a repeatable build time improvement.

Keep the existing public package and private runtime exporter. Separating
publisher dependencies saves 42 resolved packages for the sample. The
remaining size difference is under 0.4 MB. Keep the optional WinSparkle
binding in the host and avoid independent native release trains until
there is stronger evidence. Reproduce on a provisioned Mac using
`python3 tool/measure_runtime.py`. The script expects the pinned SDK in
the default FVM cache and pre-resolved dependencies. It creates temporary
applications and invokes Xcode. Use `python3 tool/verify_publisher.py`
and `python3 tool/verify_preview.py --offline` for publisher and previous
API checks.
