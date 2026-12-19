# B-58 spike · Vision FeaturePrint throughput, matrix latency, and threshold calibration

Spike code: the `SimilaritySpike` tool in `Packages/Imaging`. Re-run with:

```sh
swift build --package-path Packages/Imaging -c release --product SimilaritySpike
Packages/Imaging/.build/release/SimilaritySpike info TestData
Packages/Imaging/.build/release/SimilaritySpike throughput TestData
Packages/Imaging/.build/release/SimilaritySpike throughput TestData/bench/24mp-1000 --limit 200
Packages/Imaging/.build/release/SimilaritySpike matrix --dim 768
Packages/Imaging/.build/release/SimilaritySpike calibrate TestData
```

All measurements ran on the reference Mac (`ADR-003`).
No files in `TestData/` or `~/Library/Caches/com.thanosam.Oxys/` were modified.
`SimilaritySpike` writes temporary thumbnails to `FileManager.default.temporaryDirectory` and deletes them on exit.

> [!IMPORTANT]
> **Summary verdict:** `VNGenerateImageFeaturePrintRequest` revision `2` produces 768-element `Float32` vectors that compress cleanly to 1,536-byte `Float16` vectors.
> Optimal Vision concurrency is `3` (~376–399 images/s).
> Tiled `cblas_sgemm` matches 7,000 vectors in 45.5 ms.
> Fall back to `PreviewSource.decodeGrid(longEdge: 512)`, not `320`, so cache misses stay consistent with 512 px cache hits.

## Hardware and software

| Field | Value |
| --- | --- |
| CPU | Apple M4 (10 cores: 4 P-cores, 6 E-cores) |
| Memory | 24.0 GB |
| OS | macOS 27.3 (Build `26C62`) |
| Vision request | `VNGenerateImageFeaturePrintRequest` |
| Vision `currentRevision` | `2` (2 supported revisions) |
| Output `elementCount` | `768` |
| Output `elementType` | `float` (4 bytes/element, 3,072 bytes raw) |
| Quantized `Float16` size | 1,536 bytes (1.50 KiB) per photo |
| 7,000-photo `Float16` footprint | 10.25 MiB |
| Cold first-request latency | 94.36 ms |

Vision requires an unsandboxed process for `CVPixelBufferPool` creation (`kIOSurfaceMethodSetCoreVideoBridgedKeys` fails inside strict terminal sandboxes).
Oxys runs unsandboxed, so production calls run normally.

## Decode cost and cross-source fidelity

We measured single-threaded decode latency across two sets: 28 mixed-camera files (`TestData/`) and 200 files (`TestData/bench/24mp-1000`).

| Dataset | Source | Mean ms | p50 ms | p95 ms | Max ms |
| --- | --- | ---: | ---: | ---: | ---: |
| `TestData` (`n=28`) | `DiskThumbnailCache` 512 px hit | 0.71 | 0.67 | 0.85 | 2.58 |
| `TestData` (`n=28`) | `PreviewSource` 320 px fallback | 4.33 | 3.63 | 13.03 | 14.42 |
| `TestData` (`n=28`) | `PreviewSource` 512 px decode | 8.83 | 6.93 | 21.81 | 48.19 |
| `24mp-1000` (`n=200`) | `DiskThumbnailCache` 512 px hit | 0.55 | 0.54 | 0.76 | 0.77 |
| `24mp-1000` (`n=200`) | `PreviewSource` 320 px fallback | 2.24 | 2.05 | 4.17 | 4.31 |
| `24mp-1000` (`n=200`) | `PreviewSource` 512 px decode | 4.18 | 4.52 | 8.09 | 9.90 |

We compared Vision cosine similarity across sources for the same 20 photos:

| Dataset | Pair | Min | Mean | p50 | Max |
| --- | --- | ---: | ---: | ---: | ---: |
| `TestData` (`n=20`) | `DiskCache512` vs `Preview512` | 0.8857 | 0.9528 | 0.9601 | 0.9998 |
| `TestData` (`n=20`) | `DiskCache512` vs `Preview320` | 0.7594 | 0.8356 | 0.8273 | 0.9677 |
| `TestData` (`n=20`) | `Preview512` vs `Preview320` | 0.7835 | 0.8765 | 0.8694 | 1.0000 |
| `24mp-1000` (`n=20`) | `DiskCache512` vs `Preview512` | 0.8896 | 0.9526 | 0.9717 | 0.9963 |
| `24mp-1000` (`n=20`) | `DiskCache512` vs `Preview320` | 0.8086 | 0.8676 | 0.8673 | 0.9677 |
| `24mp-1000` (`n=20`) | `Preview512` vs `Preview320` | 0.8286 | 0.9000 | 0.9116 | 0.9713 |

**Key finding:** Mixing 512 px cache hits with 320 px fallbacks lowers identical-photo cosine similarity to `0.7594`.
Use `PreviewSource.decodeGrid(longEdge: 512)` on cache misses instead of `320 px`.
That keeps identical-photo agreement at `0.953` mean (`0.886` min) and costs only 2–4 ms extra per miss.

## Vision extraction throughput

Each benchmark warmed up Vision on 5 images before timing concurrency `1` through `4`.
Workers created a fresh `VNImageRequestHandler` and `VNGenerateImageFeaturePrintRequest` inside an `autoreleasepool` per image.

### `TestData/bench/24mp-1000` (`n=200`)

| Pipeline | C | Total ms | img/s | Mean ms | p50 ms | p95 ms | Peak `phys_footprint` MB | `ru_maxrss` MB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Vision-only (in-memory 512 px) | 1 | 1362.2 | 146.8 | 6.81 | 5.67 | 11.05 | 193.9 | 335.9 |
| Vision-only (in-memory 512 px) | 2 | 755.3 | 264.8 | 7.53 | 7.16 | 11.27 | 196.7 | 472.6 |
| Vision-only (in-memory 512 px) | 3 | 702.5 | 284.7 | 10.49 | 10.51 | 12.86 | 199.0 | 519.6 |
| Vision-only (in-memory 512 px) | 4 | 688.7 | 290.4 | 13.66 | 13.62 | 16.74 | 200.6 | 521.8 |
| `DiskThumbnailCache` 512 px + Vision | 1 | 1242.9 | 160.9 | 6.21 | 5.15 | 11.08 | 200.7 | 522.8 |
| `DiskThumbnailCache` 512 px + Vision | 2 | 626.3 | 319.4 | 6.25 | 5.49 | 10.89 | 199.5 | 522.8 |
| `DiskThumbnailCache` 512 px + Vision | 3 | 531.5 | 376.3 | 7.93 | 7.77 | 9.97 | 200.1 | 523.9 |
| `DiskThumbnailCache` 512 px + Vision | 4 | 525.0 | 380.9 | 10.42 | 10.26 | 11.93 | 201.2 | 525.2 |
| `PreviewSource` 320 px + Vision | 1 | 1390.8 | 143.8 | 6.95 | 5.64 | 11.81 | 200.9 | 525.2 |
| `PreviewSource` 320 px + Vision | 2 | 711.0 | 281.3 | 7.08 | 5.62 | 12.92 | 200.5 | 525.2 |
| `PreviewSource` 320 px + Vision | 3 | 518.1 | 386.1 | 7.73 | 7.12 | 11.72 | 202.9 | 526.5 |
| `PreviewSource` 320 px + Vision | 4 | 501.9 | 398.5 | 9.96 | 9.94 | 12.66 | 204.0 | 527.9 |

### `TestData` (`n=28`, mixed cameras)

| Pipeline | C | Total ms | img/s | p95 ms | Peak `phys_footprint` MB | `ru_maxrss` MB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Vision-only (in-memory 512 px) | 1 | 106.8 | 262.2 | 6.83 | 84.9 | 110.9 |
| Vision-only (in-memory 512 px) | 2 | 73.7 | 379.7 | 6.66 | 87.1 | 130.7 |
| Vision-only (in-memory 512 px) | 3 | 73.3 | 382.2 | 10.68 | 89.2 | 150.5 |
| Vision-only (in-memory 512 px) | 4 | 77.9 | 359.3 | 11.86 | 91.6 | 170.6 |
| `DiskThumbnailCache` 512 px + Vision | 1 | 147.2 | 190.2 | 7.27 | 91.6 | 173.3 |
| `DiskThumbnailCache` 512 px + Vision | 2 | 77.7 | 360.2 | 9.25 | 91.4 | 174.3 |
| `DiskThumbnailCache` 512 px + Vision | 3 | 70.1 | 399.2 | 9.35 | 92.0 | 175.2 |
| `DiskThumbnailCache` 512 px + Vision | 4 | 71.7 | 390.7 | 12.74 | 92.9 | 176.2 |

**Recommendation:** Use Vision inference concurrency `3` (capped by `min(3, P-cores)`).
On `24mp-1000`, `C=4` adds only 1.2% throughput over `C=3` while raising p95 latency by 20%.
On mixed `TestData`, `C=3` outperforms `C=4` outright.
At `~376 img/s` with warm thumbnails, indexing 3,000 photos takes ~8 s and 7,000 photos takes ~19 s.

## Tiled `cblas_sgemm` benchmark

We generated deterministic unit-norm `Float16` vectors (`D = 768`) with 10% planted near-duplicate clusters.
Each run computed upper-triangular cosine similarity with sparse floor `>= 0.70` and dropped dense vectors immediately.

- Compile flag: `-DACCELERATE_NEW_LAPACK` eliminates macOS 13.3+ `cblas_sgemm` deprecation warnings with zero code changes.
- Verification (`N = 256`, `tile = 64` vs naive `Float32` dot products): `50/50` exact edge set match, `maxDiff = 0.000000`.

| Vectors (`N`) | Tile size | Vector MiB | Elapsed ms | Sparse edges (`>= 0.70`) | Before MB | Peak MB | After drop MB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 1,024 | 1.46 | 1.73 | 200 | 3.4 | 15.2 | 15.2 |
| 3,000 | 1,024 | 4.39 | 10.14 | 600 | 19.7 | 20.9 | 20.9 |
| 7,000 | 1,024 | 10.25 | 45.48 | 1,400 | 31.6 | 31.7 | 31.7 |
| 1,000 | 512 | 1.46 | 1.50 | 200 | 31.7 | 35.2 | 35.2 |
| 3,000 | 512 | 4.39 | 8.93 | 600 | 35.2 | 35.2 | 35.2 |
| 7,000 | 512 | 10.25 | 43.37 | 1,400 | 35.2 | 35.3 | 35.3 |

`tile = 512` is slightly faster than `tile = 1,024` (4.6% faster at `N=7,000`) and uses one quarter the scratch output buffer (1 MiB vs 4 MiB).
Both easily beat the `B-62` budget.

## Accuracy and threshold calibration

We extracted 28 real photos from `TestData/` and computed both cosine similarity and `VNFeaturePrintObservation.computeDistance`.

- `Float16` quantization error `|cos32 - cos16|` across all 378 pairs: mean `0.000066`, p95 `0.000164`, max `0.000396`.

### Real `TestData/` pairs

| Category | Pairs (`n`) | Min | p10 | p50 | p90 | p95 | Max |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Same-scene multi-format (Sony A7R IV/V) | 7 | 0.9618 | 0.9618 | 0.9748 | 0.9906 | 0.9906 | 0.9906 |
| All pairs (`cosine`) | 378 | 0.1427 | 0.2515 | 0.3552 | 0.5526 | 0.6215 | 0.9906 |
| Cross-camera unrelated (`cosine`) | 311 | 0.1427 | 0.2477 | 0.3521 | 0.5344 | 0.5952 | 0.7244 |
| Cross-camera unrelated (`VisionDist`) | 311 | 0.7426 | 0.9647 | 1.1386 | 1.2270 | 1.2457 | 1.3099 |

### Controlled in-memory perturbations (`n = 12` diverse photos)

| Perturbation | Cosine min | Cosine p10 | Cosine p50 | Cosine p90 | Cosine max | VisionDist p50 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| JPEG re-encode (`Q=0.85`) | 0.8896 | 0.9167 | 0.9660 | 0.9963 | 0.9977 | 0.2826 |
| JPEG re-encode (`Q=0.60`) | 0.8384 | 0.8535 | 0.9104 | 0.9788 | 0.9909 | 0.4566 |
| Downscale to `320 px` | 0.8123 | 0.8286 | 0.8704 | 0.9461 | 0.9746 | 0.5149 |
| Burst (1.5% crop, +0.15 EV, 0.5°) | 0.8243 | 0.8635 | 0.9532 | 0.9841 | 0.9880 | 0.3357 |
| Slight reframe (8% crop, +0.35 EV, 2°) | 0.8016 | 0.8295 | 0.8772 | 0.9564 | 0.9597 | 0.4996 |
| Moderate reframe (18% crop, -0.6 EV, 4°) | 0.7843 | 0.7908 | 0.8266 | 0.8901 | 0.9166 | 0.5920 |
| Heavy crop (35%) | 0.7450 | 0.7721 | 0.8349 | 0.8807 | 0.8874 | 0.5761 |
| Horizontal flip | 0.7340 | 0.7378 | 0.9862 | 0.9909 | 0.9912 | 0.1731 |

Cosine similarity separates duplicates and bursts (`0.86–0.99`) cleanly from unrelated photos (`p95 = 0.5952`, `max = 0.7244`).
Note that Vision feature prints are largely flip-invariant (`p50 = 0.9862` for horizontal flip).

## Recommendations for `ADR-020` and `B-59`..`B-62`

| Setting | Recommended value | Rationale |
| --- | --- | --- |
| `SimilarityThreshold.tight` | `0.90` | Exact duplicates, same-scene formats, and tight bursts; large margin above unrelated `max=0.7244`. |
| `SimilarityThreshold.balanced` (default) | `0.84` | Bursts (`p10=0.8635`) and slight reframes (`p50=0.8772`); zero false positives on `TestData/`. |
| `SimilarityThreshold.loose` | `0.78` | Moderate reframes (`min=0.7843`) and heavy crops (`p50=0.8349`); above unrelated `max=0.7244`. |
| Sparse matrix edge floor | `0.70` | Retains all presets plus manual margin; matches `ADR-020` (lower to `0.65` if slider explores below `0.70`). |
| Vision inference concurrency | `min(3, P-cores)` | Peaks throughput (`~376–399 img/s`) with lower p95 latency than `4`. |
| Fallback decode edge | `512 px` (not `320 px`) | Prevents cross-resolution drift (`0.7594` min) against `DiskThumbnailCache` 512 px hits. |
| Matrix `tileSize` | `512` (or `1024`) | `512` is slightly faster (43.4 ms vs 45.5 ms at 7k) and uses 1 MiB scratch instead of 4 MiB. |
| Accelerate build flag | `-DACCELERATE_NEW_LAPACK` | Required on macOS 27.3 SDK to compile `cblas_sgemm` without warnings. |
