# MacView

Native macOS Activity Monitor & Hardware Counter Telemetry application built in Swift, SwiftUI, Swift Charts, and C/Objective-C low-level kernel/hardware bridges.

## Features

- **CPU & Silicon Topology**: Stacked System + User CPU chart, per-core live utilization grouped dynamically by performance level (`Super` / `Performance` / `Efficiency`), load averages, uptime, IOReport DVFM cluster frequencies & active residencies (including Apple M5 Max `PCPU` / `MCPU0` / `MCPU1` clocks), **rootless per-cluster Memory Cache (`M$`), DRAM & Core Block stalls (`PMP0`)**, plus live non-root user-space hardware IPC via `proc_pid_rusage`.
- **Hardware PMU Counters, CPU Caches & Matrix Engine (`kpc` + `kperfdata`)**:
  - System-wide & per-core **IPC**, **GIPS**, and effective clock (GHz)
  - **L1 Instruction & L1 Data Cache** hit rates, misses/s, MPKI, L1D fill bandwidth, and L1D dirty writeback bandwidth
  - **Private L2 / Shared L2 Cache** hit rates & misses
  - **Load Data Source Breakdown** (Store-to-Load Forwarding, Private L2, Shared L2, Same-Cluster Core, Cross-Cluster Coherency, Memory Cache / DRAM) & Atomic/Lock Contention
  - **Branch Predictor** accuracy & MPKI, **L1D / L1I / L2 TLB** misses, **Frontend & Backend Pipeline Stalls**, and **Load/Store / SIMD** uop mix
  - **Apple Silicon Matrix Engine (SME2)**: Dedicated `kpc` profile for SME2 matrix ALU, LD/ST, Int SME uops, Streaming Mode (`SM`) enables, Core Wait %, LD Blocked, and cross-page (`XPG`) uops
  - Selectable counter profiles (`All (Mux)`, `Caches`, `Load Sources`, `Pipeline`, `Matrix (SME2)`) with clear active/paused section indicators
- **GPU & Neural Engine (Zero-Root Hardware Instrumentation)**:
  - **GPU**: Device/Renderer/Tiler utilization %, live DVFM clock (`GPUPH`) & active residency, **AGX Core + AFR Fabric power (Watts)** & SMC GPU die temperature (°C), **Apple Fabric (`AF BW`) vs DRAM (`DCS BW`) bandwidth** (revealing System-Level Cache absorption), **hardware memory latency (avg & p95 cycles)** & in-flight transactions (`PMP0 AGX`), per-engine submission queues (**Compute `CDM`**, **Geometry `GTP`**, **Fragment `FRG`**), memory/tiling/parameter-buffer/split-scene telemetry, throttling & lost-performance reason codes (`PMU_RC`, `CS Throttle DPE`), and **per-process GPU % & cumulative GPU Time**.
  - **Apple Neural Engine (ANE)**: Driver & Secure Exclave status (`AppleH16ANEInterface`), **dual-link L0/L1 Fabric & DRAM bandwidth** (`PMP0`), SoC-NI uplink bandwidth, **Compute Engine Engagement % (`Fast-Die CE`)**, voltage/overdrive floor residency (`VMIN`/`VNOM`/`VMAX`/`VOVD`), and hardware throttling triggers (`HW`, `PPT`, `ADCLK`/`DITHER`, `SW`).
- **Thermals, Fans & Full SMC Power Rails**: Live **AppleSMC** cooling fan tachometers (RPM, target, min/max & duty cycle), full voltage/current power rail breakdown (`PSTR` System Total, `PDTR` DC-In, `PHPC` SoC Compute, `PMVR`, `PSVR`, `PPSM`, etc.), **6-category Thermal Sensor Matrix** (`CPU / SoC`, `GPU`, `NAND / SSD`, `Memory / VR`, `Power`, `Board`), and `IOPMCopyCPUPowerStatus` CPU thermal speed-limit %.
- **Battery & Charger Hardware Telemetry (`AppleSmartBattery` + `IOPowerSources`)**: Live charge level (`%`, `mAh`, `Wh`), signed battery power flow (W), pack voltage & amperage, Apple Silicon `PowerTelemetryData` (**Adapter Input W**, **System Load W**, **Conversion Loss W**), time to full / empty, cycle count & health % (raw & nominal), live + lifetime temperature, **Power Adapter & Charger** negotiation (rated W/V/A, live DC-in, PMU limits, Optimized Battery Charging), **per-cell / per-bank voltage balance (`Δ mV`), `Qmax`, internal resistance (`mΩ`) & DoD**, and gas gauge lifetime diagnostics.
- **Media Engines, Display Pipelines, External Buses & Audio**:
  - Dedicated hardware codec & display bandwidth (`PMP0`): **ProRes**, **AVD** Video Decode, **AVE** Video Encode, **MSR** Scalers, **SCODEC**, **JPEG**, plus **per-display ProMotion / VRR live FPS (`DCP` / `DCPEXT0–3`)**, fine-grained per-pipe BWR scanout bandwidth, panel APL, and `NSScreen` HDR headroom
  - External & storage fabrics: **Thunderbolt / USB4 (`ATC0–3`)**, **PCIe** (+ port Watts), **NVMe (`ANS`)** fabric bandwidth, plus live **IOKit USB & PCIe Device Topology** with negotiated link speeds
  - **Real-Time Audio (CoreAudio & IOAudio2)**: All Built-in, USB DAC, DisplayPort, HDMI, Bluetooth & AirPlay endpoints (`PLAYING` / `Idle`, sample rate, channels, bit depth, PCM bitrate, buffer latency), live streaming apps (`OUT` / `IN`), and built-in IOAudio2 DMA margins & XRuns
- **Memory & Hardware Bandwidth**: Unified memory composition (App, Wired, Compressed + compression ratio, File Cache, Purgeable, Free), swap & pressure level, Mach VM paging/faults/compressor rates, and **DRAM Read/Write/Total Bandwidth (GB/s)** via `IOReport` (`PMP0 DCS BW` / `AMC Stats`) + PMU Cache-to-DRAM bandwidth.
- **Disk, Storage & NVMe SMART Health**: Physical `IOBlockStorageDriver` Read/Write MB/s, IOPS, average Read/Write latency (ms), **zero-root NVMe SSD SMART health & wear** (temperature, wear %, available spare %, lifetime TB read & written, power-on hours, power cycles, unsafe shutdowns, media errors), mounted volume capacity, **APFS purgeable space & local snapshots**, and top disk-active processes.
- **Network, Wi-Fi PHY/Airtime, Per-Process Traffic & Sockets**: Per-interface RX/TX throughput, packets/s, link speed, MTU, IPv4/IPv6, errors/drops, kernel TCP/UDP/IP protocol counters (including live **TCP Retransmit %**), **CoreWLAN Wi-Fi PHY radio** + **IOReport Deep Wi-Fi Airtime** (Channel Busy CCA %, IBSS/OBSS/Interference breakdown, PHY Mode/MIMO NSS, expected peak latency, BT Coexistence), **per-process RX/TX** (`NetworkStatistics.framework`), and filterable **live TCP/UDP sockets** (`PROC_PIDFDSOCKETINFO`).
- **Kernel Scheduler & Hardware Interrupts (IRQs)**: Live aggregate context switches/s, Mach & Unix/BSD syscalls/s, page faults/s, runnable threads, total open file descriptors, and searchable **per-device Hardware Interrupts** (`IOReport Interrupt Statistics` 1st-level, 2nd-level & handler CPU µs/s).
- **Activity Monitor Process Table, Process Tree & Deep Inspector**: Searchable, filterable, sortable **Flat Table** and **Parent→Child Process Tree** (with rolled-up subtree CPU & Memory), live GPU %, hardware IPC, Energy Impact, and **Deep Process Inspector** (full `KERN_PROCARGS2` command line, peak memory, write amplification, live **Threads** table, and searchable **Open Files & Sockets** per PID).
- **Power-User Workflows & Live Controls**: `0.1s` (10 Hz) to `5s` sampling intervals, **interactive hover chart crosshairs**, **automatic throttle & anomaly detection** (with chart markers & event log), **Session Recording** with **CSV / JSON / Perfetto (`ui.perfetto.dev`)** export, **customizable Menu Bar readouts**, **Always-on-Top Floating Mini HUD**, and full keyboard navigation (`1–9`, `0`, `-`, `=`, `⌘` shortcuts, `Tab` / `Shift+Tab`).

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

