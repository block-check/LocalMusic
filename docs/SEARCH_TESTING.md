# Search integration coverage

`python3 tests/run_search_integration.py` builds a dedicated host executable from
production LMHTTPTransport, LMTransportRules, LMAPIClient, LMSearchJSON,
LMSearchResults and LMDiagnosticReport. It connects through real mbedTLS to a
loopback TLS fixture, verifies a temporary CA and the real API hostname, then
runs the actual request builder, transport, compatibility JSON decoder and
result normalization. There are no real account credentials or public requests.

Only this test executable redirects API DNS/port to loopback and selects its
fixture CA. Production host validation and HTTPS checks still run. Diagnostics
use a temporary Documents directory. The public-service access token is replaced
with a clearly synthetic fixture value. None of these hooks ship in the IPA.

This suite has its own dispatch header; the common synchronous adapter used by
older host contract suites is unchanged. Main-queue blocks are copied into
NSObject wrappers and pumped on the actual host main thread. A test-only wrapper
calls the original transport delivery method, then installs an autoreleased
sentinel into that worker's actual pool. The queued callback cannot run until
the sentinel is deallocated by the worker pool drain. This checks callback
payload ownership after the pool has drained, rather than immediately invoking
the callback on its producing worker.

The generic GNU BlocksRuntime does not provide Apple's captured-Objective-C
object retain/release integration. A test-only ABI bridge supplies MRC object
ownership while forwarding block/byref handling to BlocksRuntime. An independent
captured-object lifetime canary verifies that the bridge and queued adapter
retain an object across its original autorelease-pool drain, then release it
after callback execution. This is an explicit host compatibility adapter, not
an assertion that GNUstep reproduces every Apple runtime behavior.

NSJSONSerialization's JSON decoder is interposed to return an error and count
unexpected calls. Every Search case requires zero such calls, proving that the
connected production Search path uses LMSearchJSON. JSON report encoding is
still permitted; it is unrelated to response decoding.

Fixtures include a valid response exactly 78,698 bytes long (matching the
reported device response size, without copying account data), both fixed-length
and chunked delivery, Unicode and escaped strings, all four result kinds, empty
results, HTTP/API errors, malformed/invalid-UTF8 JSON, duplicate-member compatibility, oversized
Search responses and invalid result structure. Assertions check the actual
normalized result model, completion count, main-thread delivery, drained worker
pools, queue cleanup, outbound OAuth isolation and absence of cookies/internal
scheduling headers. Two overlapping requests also exercise deferred completion;
its ordering is controlled by a local fixture handshake, not a timing sleep.

Build-time and post-run source SHA256 guards reject source changes during the
suite. A successful full run writes `build/search-integration-report.json` with
per-case results and production source provenance. A failing assertion is a
failure, not a successful overall integration receipt.

This is **not** a UIKit test and does not establish keyboard/search-bar behavior,
view layout, table rendering, UI generation suppression or physical iOS6 runtime
behavior. The connected chain reaches the same production normalization model
consumed by the controller. Actual device Search verification remains necessary;
the paused emulator is not resumed by this suite.

The overlapping-request case has an additional GNUstep-specific setup. In
[GNUstep Base 1.29's queue scheduler](https://github.com/gnustep/libs-base/blob/base-1_29_0/Source/NSOperation.m#L1119),
worker creation tests the pending-list count before appending the new operation.
A sole worker that already consumed its operation can leave a second ready
operation waiting, despite a maximum concurrency of two. The initial strict
barrier test exposed this: queue maximum=2, count=2, one executing and one ready
but not executing; the second request arrived only after the first fixture's
8-second barrier expired. Pumping NSRunLoop alone did not resolve it.

Only for the overlapping case, three bounded no-I/O NSInvocationOperations warm
this host worker pool under a temporary limit of three. After the warmup joins,
the queue limit is restored and asserted to be the production value of two
**before any Search request**. Both actual Search requests then use the unchanged
production transport. The slow server still waits for acknowledgement written
only by the fast actual API completion on the main thread; its ordering
assertion is not replaced with a timing sleep or removed. This host setup does
not prove Apple NSOperationQueue's scheduler behavior. It avoids attributing a
known GNUstep scheduler artifact to the iOS application.

A real unauthenticated API response subsequently revealed repeated `albums`
members with different values. The decoder now follows last-member-wins
semantics while still counting every member against its resource budgets. A
connected TLS fixture emits a wrong first album followed by the correct final
album and requires the final value to survive API/model normalization. The
older duplicate-root-result case still fails because its last empty result has
no valid Search model; this is a model-shape rejection, not duplicate-key
rejection. No real account response is committed as a test fixture.

Connected MIME cases also cover HTTP200 HTML, HTML mislabeled as JSON,
text/plain containing valid JSON, missing-MIME HTML, missing-MIME valid JSON and
application/octet-stream valid JSON. These exercise the production Search-only
MIME/prefix gate over actual TLS bytes, complementing the API contract tests.
