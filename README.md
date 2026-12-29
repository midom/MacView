# MacView

Native macOS Activity Monitor & Hardware Counter Telemetry application built in Swift, SwiftUI, Swift Charts, and C/Objective-C low-level kernel/hardware bridges.

## Features

- **CPU & Silicon Topology**: Stacked System + User CPU chart, per-core live utilization grouped dynamically by performance level (`Super` / `Performance` / `Efficiency`), load averages, uptime, IOReport DVFM cluster frequencies & active residencies (including Apple M5 Max `PCPU` / `MCPU0` / `MCPU1` clocks), plus live non-root user-space hardware IPC via `proc_pid_rusage`.
- **Hardware PMU Counters & CPU Caches (`kpc` + `kperfdata`)**:
  - System-wide & per-core **IPC**, **GIPS**, and effective clock (GHz)
  - **L1 Instruction & L1 Data Cache** hit rates, misses/s, MPKI, L1D fill bandwidth, and L1D dirty writeback bandwidth
  - **Private L2 / Shared L2 Cache** hit rates & misses
  - **Load Data Source Breakdown** (Store-to-Load Forwarding, Private L2, Shared L2, Same-Cluster Core, Cross-Cluster Coherency, Memory Cache / DRAM) & Atomic/Lock Contention
  - **Branch Predictor** accuracy & MPKI, **L1D / L1I / L2 TLB** misses, **Frontend & Backend Pipeline Stalls**, and **Load/Store / SIMD** uop mix
  - Selectable counter profiles (`All (Multiplexed)`, `Cache Hierarchy`, `Load Data Sources`, `Pipeline & Stalls`) with clear active/paused section indicators
- **GPU & Neural Engine (Zero-Root Hardware Instrumentation)**:
  - **GPU**: Device/Renderer/Tiler utilization %, live DVFM clock (`GPUPH`) & active residency, **AGX Core + AFR Fabric power (Watts)** & SMC GPU die temperature (°C), **Apple Fabric (`AF BW`) vs DRAM (`DCS BW`) bandwidth** (revealing System-Level Cache absorption), **hardware memory latency (avg & p95 cycles)** & in-flight transactions (`PMP0 AGX`), per-engine submission queues (**Compute `CDM`**, **Geometry `GTP`**, **Fragment `FRG`**), memory/tiling/parameter-buffer/split-scene telemetry, throttling & lost-performance reason codes (`PMU_RC`, `CS Throttle DPE`), and **per-process GPU % & cumulative GPU Time**.
  - **Apple Neural Engine (ANE)**: Driver & Secure Exclave status (`AppleH16ANEInterface`), **dual-link L0/L1 Fabric & DRAM bandwidth** (`PMP0`), SoC-NI uplink bandwidth, **Compute Engine Engagement % (`Fast-Die CE`)**, voltage/overdrive floor residency (`VMIN`/`VNOM`/`VMAX`/`VOVD`), and hardware throttling triggers (`HW`, `PPT`, `ADCLK`/`DITHER`, `SW`).
- **Memory & Hardware Bandwidth**: Unified memory composition (App, Wired, Compressed + compression ratio, File Cache, Purgeable, Free), swap & pressure level, Mach VM paging/faults/compressor rates, and **DRAM Read/Write/Total Bandwidth (GB/s)** via `IOReport` (`PMP0 DCS BW` / `AMC Stats`) + PMU Cache-to-DRAM bandwidth.
- **Power, GPU & Thermals**: Real board/system power via **AppleSMC** (`PSTR`, `PHPC`, `PDTR`), per-domain power via `IOReport` (`Energy Model` / `PMP0 Energy`), `IOAccelerator` GPU utilization (Device/Renderer/Tiler %) & memory, battery, and thermal state.
- **Disk & Storage I/O**: Physical `IOBlockStorageDriver` Read/Write MB/s, IOPS, average Read/Write latency (ms), mounted volume capacity, and top disk-active processes.
- **Network**: Per-interface RX/TX throughput, packets/s, link speed, MTU, IPv4/IPv6, errors/drops, plus kernel TCP/UDP/IP protocol counters (including live **TCP Retransmit %**).
- **Activity Monitor Process Table**: Searchable, filterable, sortable table with CPU %, **live GPU %**, **live hardware IPC**, Memory Footprint/RSS, Disk Read/Write/s, Threads, Process Inspector (including GPU Time & Instr/s), and Terminate / Force Quit.
- **Live Controls**: `0.1s` (10 Hz) to `5s` sampling intervals, right-aligned fixed-window oscilloscope charts, Pause/Resume, Menu Bar mini-monitor, and JSON snapshot export.

## Requirements

- macOS 14.0+ (tested on Apple Silicon M5 Max / macOS 27)
- Xcode / Swift 6 toolchain

## Build & Run

```bash
./scripts/build_app.sh
open build/MacView.app
```

To run the bridge test suite:

```bash
swift test
```

## Enabling Full Hardware PMU Counters

macOS requires administrator privileges to program system-wide hardware PMU counters (`kpc`). MacView supports two modes:

1. **One-click inside MacView** (recommended): Launch `MacView.app` normally and click **Enable Hardware PMU** in the toolbar or **Hardware & Caches** tab. MacView spawns its bundled `MacViewPMUHelper` via the native macOS admin authorization dialog, streams per-core counter deltas over a user-restricted (`0600`) Unix domain socket, and cleanly restores hardware counters when disabled or when MacView quits.
2. **CLI verification**:
   ```bash
   sudo build/MacView.app/Contents/MacOS/MacViewPMUHelper --once
   ```

## License

Licensed under the [Apache License, Version 2.0](LICENSE).

