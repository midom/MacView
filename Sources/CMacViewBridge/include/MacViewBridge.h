#ifndef MACVIEW_BRIDGE_H
#define MACVIEW_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MV_MAX_PERF_LEVELS 4
#define MV_MAX_CORES 128
#define MV_MAX_DISKS 32
#define MV_MAX_VOLUMES 32
#define MV_MAX_IFACES 48
#define MV_MAX_CLUSTERS 16
#define MV_MAX_BW_CHANNELS 32
#define MV_MAX_PMU_EVENTS 32
#define MV_MAX_GPU_PROCS 128
#define MV_MAX_FANS 8
#define MV_MAX_TEMP_SENSORS 64
#define MV_MAX_POWER_RAILS 24
#define MV_MAX_NVME_SMART 8
#define MV_MAX_SOCKETS 256
#define MV_MAX_NET_PROCS 128
#define MV_MAX_IRQS 64
#define MV_MAX_CPU_STALL_CLUSTERS 8
#define MV_MAX_AUDIO_DEVICES 16
#define MV_MAX_AUDIO_PROCS 32
#define MV_MAX_DISPLAYS 8
#define MV_MAX_USB_DEVICES 64
#define MV_MAX_PCIE_DEVICES 48
#define MV_MAX_SNAPSHOTS 32
#define MV_MAX_PROC_THREADS 64
#define MV_MAX_PROC_FDS 128
#define MV_MAX_BATTERY_CELLS 8

// ---------------------------------------------------------------------------
// 1. System Topology & Hardware Info
// ---------------------------------------------------------------------------

typedef struct {
    char name[64];
    uint32_t physical_cpus;
    uint32_t logical_cpus;
    uint64_t l1i_cache_bytes;
    uint64_t l1d_cache_bytes;
    uint64_t l2_cache_bytes;
    uint32_t cpus_per_l2;
} mv_perf_level_t;

typedef struct {
    char cpu_brand[128];
    char model_id[64];
    char arch[32];
    char os_version[64];
    char gpu_model[128];
    uint32_t gpu_core_count;
    uint64_t total_memory_bytes;
    uint64_t page_size_bytes;
    uint64_t cache_line_bytes;
    uint32_t physical_cpu_count;
    uint32_t logical_cpu_count;
    uint32_t perf_level_count;
    mv_perf_level_t perf_levels[MV_MAX_PERF_LEVELS];
    bool has_sme;
    bool has_sme2;
    bool has_mte;
    bool is_apple_silicon;
} mv_system_info_t;

bool mv_get_system_info(mv_system_info_t *out_info);

// ---------------------------------------------------------------------------
// 2. CPU Ticks & Load
// ---------------------------------------------------------------------------

typedef struct {
    uint64_t user;
    uint64_t system;
    uint64_t idle;
    uint64_t nice;
} mv_cpu_ticks_t;

typedef struct {
    uint32_t core_count;
    mv_cpu_ticks_t cores[MV_MAX_CORES];
    double load_avg[3];
    double uptime_seconds;
    uint32_t process_count;
    uint32_t thread_count;
} mv_cpu_snapshot_t;

bool mv_sample_cpu(mv_cpu_snapshot_t *out_snap);

// ---------------------------------------------------------------------------
// 3. Memory & VM Stats
// ---------------------------------------------------------------------------

typedef struct {
    uint64_t total_bytes;
    uint64_t active_bytes;
    uint64_t inactive_bytes;
    uint64_t wired_bytes;
    uint64_t speculative_bytes;
    uint64_t compressor_bytes;           // physical bytes occupied by compressor
    uint64_t compressed_uncompressed_bytes; // original size of compressed pages
    uint64_t purgeable_bytes;
    uint64_t external_bytes;             // file-backed cache
    uint64_t internal_bytes;             // app / anonymous memory
    uint64_t free_bytes;
    uint64_t swap_total_bytes;
    uint64_t swap_used_bytes;
    int32_t memory_pressure_level;       // 1 = normal, 2 = warn, 4 = critical
    // Cumulative VM event counters
    uint64_t faults;
    uint64_t cow_faults;
    uint64_t zero_fills;
    uint64_t reactivations;
    uint64_t pageins;
    uint64_t pageouts;
    uint64_t compressions;
    uint64_t decompressions;
    uint64_t swapins;
    uint64_t swapouts;
    uint64_t lookups;
    uint64_t hits;
} mv_memory_snapshot_t;

bool mv_sample_memory(mv_memory_snapshot_t *out_snap);

// ---------------------------------------------------------------------------
// 4. Disk & Storage I/O
// ---------------------------------------------------------------------------

typedef struct {
    char name[64];
    uint64_t bytes_read;
    uint64_t bytes_written;
    uint64_t ops_read;
    uint64_t ops_written;
    uint64_t read_time_ns;
    uint64_t write_time_ns;
    uint64_t errors_read;
    uint64_t errors_written;
} mv_disk_device_t;

typedef struct {
    uint32_t device_count;
    mv_disk_device_t devices[MV_MAX_DISKS];
} mv_disk_snapshot_t;

typedef struct {
    char mount_point[256];
    char device_name[128];
    char fs_type[32];
    uint64_t total_bytes;
    uint64_t free_bytes;
    uint64_t available_bytes;
} mv_volume_info_t;

typedef struct {
    uint32_t volume_count;
    mv_volume_info_t volumes[MV_MAX_VOLUMES];
} mv_volumes_snapshot_t;

bool mv_sample_disks(mv_disk_snapshot_t *out_snap);
bool mv_sample_volumes(mv_volumes_snapshot_t *out_snap);

// ---------------------------------------------------------------------------
// 5. Network Interfaces & Protocol Counters
// ---------------------------------------------------------------------------

typedef struct {
    char name[32];
    char ipv4[64];
    char ipv6[128];
    bool is_up;
    bool is_running;
    bool is_loopback;
    uint32_t mtu;
    uint64_t baudrate;
    uint64_t ibytes;
    uint64_t obytes;
    uint64_t ipackets;
    uint64_t opackets;
    uint64_t ierrors;
    uint64_t oerrors;
    uint64_t iqdrops;
} mv_net_iface_t;

typedef struct {
    uint64_t tcp_tx_packets;
    uint64_t tcp_tx_bytes;
    uint64_t tcp_rx_packets;
    uint64_t tcp_rx_bytes;
    uint64_t tcp_retransmit_packets;
    uint64_t tcp_retransmit_bytes;
    uint64_t tcp_conn_attempts;
    uint64_t tcp_conn_accepts;
    uint64_t tcp_drops;
    uint64_t udp_rx_packets;
    uint64_t udp_tx_packets;
    uint64_t udp_drops;
    uint64_t ip_rx_packets;
    uint64_t ip_tx_packets;
    uint64_t ip_dropped;
    bool valid;
} mv_net_protocol_t;

typedef struct {
    uint32_t iface_count;
    mv_net_iface_t ifaces[MV_MAX_IFACES];
    mv_net_protocol_t protocols;
} mv_net_snapshot_t;

bool mv_sample_network(mv_net_snapshot_t *out_snap);

// ---------------------------------------------------------------------------
// 6. GPU & Power / Thermal
// ---------------------------------------------------------------------------

typedef struct {
    char model[128];
    char metal_plugin[64];
    uint32_t core_count;
    double device_utilization_pct;
    double renderer_utilization_pct;
    double tiler_utilization_pct;
    uint64_t in_use_system_memory_bytes;
    uint64_t alloc_system_memory_bytes;
    uint64_t recommended_max_working_set_bytes;
    uint64_t allocated_pb_size_bytes;
    uint64_t tiled_scene_bytes;
    uint64_t split_scene_count;
    uint64_t recovery_count;
    bool valid;
} mv_gpu_snapshot_t;

typedef struct {
    int32_t pid;
    char name[64];
    char api[24];
    uint64_t accumulated_gpu_time_ns;
} mv_gpu_proc_t;

typedef struct {
    bool available;
    bool firmware_loaded;
    bool is_exclave_proxy;
    char driver_name[64];
    char matched_name[64];
} mv_ane_info_t;

typedef struct {
    bool has_battery;
    bool is_charging;
    bool on_ac_power;
    int32_t battery_percent;
    int32_t time_remaining_minutes;
    int32_t thermal_level; // 0=nominal, 1=fair, 2=serious, 3=critical
} mv_power_status_t;

bool mv_sample_gpu(mv_gpu_snapshot_t *out_snap);
uint32_t mv_sample_gpu_processes(mv_gpu_proc_t *out_procs, uint32_t max_count);
bool mv_get_ane_info(mv_ane_info_t *out_info);
bool mv_sample_power_status(mv_power_status_t *out_status);

// ---------------------------------------------------------------------------
// 7. IOReport Hardware Telemetry (Frequencies, Power, DRAM Bandwidth)
// ---------------------------------------------------------------------------

typedef struct mv_ioreport_ctx mv_ioreport_ctx_t;

typedef struct {
    char name[64];
    double frequency_mhz;
    double max_frequency_mhz;
    double active_residency_pct;
} mv_cluster_freq_t;

typedef struct {
    char name[24];
    double mcache_stall_pct;
    double dram_stall_pct;
    double core_block_slot_pct;
} mv_cpu_stall_cluster_t;

typedef struct {
    char name[64];
    double first_level_rate;
    double second_level_rate;
    double handler_cpu_us_per_sec;
} mv_irq_stat_t;

typedef struct {
    char name[24];
    double live_fps;
    double scanout_bps;
    double apl_avg;
    bool active;
} mv_display_pipe_t;

typedef struct {
    bool valid;
    char link_quality[24];
    char phy_mode[24];
    int32_t nss;
    double cca_total_pct;
    double cca_ibss_pct;
    double cca_obss_pct;
    double cca_interference_pct;
    double link_open_pct;
    double expected_latency_ms;
    bool bt_coex_enabled;
    bool bt_coex_tdm;
} mv_wifi_airtime_t;

typedef struct {
    char group[48];
    char subgroup[48];
    char name[64];
    char unit[24];
    double rate_per_sec;
    double raw_delta;
} mv_bw_channel_t;

typedef struct {
    bool valid;
    double sample_duration_sec;
    // Cluster / CPU frequencies
    uint32_t cluster_count;
    mv_cluster_freq_t clusters[MV_MAX_CLUSTERS];
    // GPU P-state frequency & extended hardware instrumentation
    double gpu_frequency_mhz;
    double gpu_max_frequency_mhz;
    double gpu_active_residency_pct;
    double gpu_temp_celsius;
    double gpu_agx_watts;
    double gpu_afr_watts;
    // GPU Fabric (AF BW) vs DRAM (DCS BW) Bandwidth (bytes/sec)
    double gpu_fabric_read_bps;
    double gpu_fabric_write_bps;
    double gpu_fabric_total_bps;
    double gpu_dram_read_bps;
    double gpu_dram_write_bps;
    double gpu_dram_total_bps;
    // GPU Hardware Memory Latency (cycles) & Outstanding Transactions
    double gpu_mem_latency_avg_cycles;
    double gpu_mem_latency_p95_cycles;
    double gpu_mem_inflight_avg;
    double gpu_mem_inflight_p95;
    // GPU Per-Engine Submission Rates (/sec)
    double gpu_compute_cdm_rate;
    double gpu_geometry_gtp_rate;
    double gpu_fragment_frg_rate;
    double gpu_total_submissions_rate;
    // GPU Throttling, Health & Lost-Performance Reason
    double gpu_cs_throttle_dpe_rate;
    double gpu_throttle_total_rate;
    double gpu_lost_perf_pct;
    char gpu_lost_perf_reason[32];
    char gpu_power_zone[32];
    uint64_t gpu_restarts_delta;
    uint64_t gpu_kills_delta;
    bool gpu_uv_warn_active;
    bool has_gpu_hw_stats;

    // Neural Engine (ANE) Hardware Instrumentation
    double ane_fabric_l0_read_bps;
    double ane_fabric_l0_write_bps;
    double ane_fabric_l1_read_bps;
    double ane_fabric_l1_write_bps;
    double ane_dram_l0_read_bps;
    double ane_dram_l0_write_bps;
    double ane_dram_l1_read_bps;
    double ane_dram_l1_write_bps;
    double ane_soc_ni_uplink_bps;
    double ane_compute_engagement_pct;
    double ane_vmin_pct;
    double ane_vnom_pct;
    double ane_vmax_pct;
    double ane_vovd_pct;
    double ane_throttle_hw_pct;
    double ane_throttle_ppt_pct;
    double ane_throttle_clk_pct;
    double ane_throttle_sw_pct;
    double ane_power_throttle_rate;
    bool has_ane_hw_stats;

    // Rootless CPU Cluster Memory/DRAM Stalls (PMP0 MACC0/MACC1/PACC — works without root!)
    uint32_t cpu_stall_cluster_count;
    mv_cpu_stall_cluster_t cpu_stall_clusters[MV_MAX_CPU_STALL_CLUSTERS];

    // Media, Video Codecs & Display Pipelines (PMP0 AF/DCS BW & SOC-NI, bytes/sec)
    double media_avd_bps;
    double media_ave_bps;
    double media_prores_bps;
    double media_msr_bps;
    double media_scodec_bps;
    double media_jpeg_bps;
    double display_int_bps;
    double display_ext_bps;
    bool has_media_stats;

    // External Buses: Thunderbolt/USB4, PCIe & NVMe Fabric (PMP0 SOC-NI & Energy Model)
    double bus_tb_atc0_bps;
    double bus_tb_atc1_bps;
    double bus_tb_atc2_bps;
    double bus_tb_atc3_bps;
    double bus_pcie_bps;
    double bus_nvme_ans_bps;
    double pcie_ports_watts;
    bool has_bus_stats;

    // Real-Time Audio / IOAudio2 DMA Margins
    double audio_sample_rate_hz;
    double audio_input_dma_margin;
    double audio_output_dma_margin;
    uint64_t audio_xruns_delta;
    bool has_audio_stats;

    // Hardware Interrupts (IOReport Interrupt Statistics by index)
    uint32_t irq_count;
    mv_irq_stat_t irqs[MV_MAX_IRQS];

    // Per-Display Hardware Pipelines (DCP / DCPEXT0..3 FPS + PMP0 BWR Scanout BW)
    uint32_t display_pipe_count;
    mv_display_pipe_t display_pipes[MV_MAX_DISPLAYS];

    // Deep Wi-Fi Radio Airtime & Contention (IOReport Interface en0/en1 + BT Coex)
    mv_wifi_airtime_t wifi_airtime;

    // Energy / Power in Watts
    double cpu_watts;
    double gpu_watts;
    double ane_watts;
    double dram_watts;
    double package_watts;
    double smc_system_watts;   // AppleSMC PSTR (real total system power)
    double smc_dcin_watts;     // AppleSMC PDTR (DC-in power)
    double smc_compute_watts;  // AppleSMC PHPC (SoC compute rail)
    char power_source[48];     // e.g. "AppleSMC + PMP0" or "IOReport"
    bool has_power_data;
    // DRAM / Memory Controller Bandwidth (bytes/sec)
    double dram_read_bytes_per_sec;
    double dram_write_bytes_per_sec;
    double dram_total_bytes_per_sec;
    bool has_dram_bw;
    // Raw discovered memory/bandwidth/fabric channels
    uint32_t bw_channel_count;
    mv_bw_channel_t bw_channels[MV_MAX_BW_CHANNELS];
} mv_ioreport_sample_t;

mv_ioreport_ctx_t *mv_ioreport_create(void);
void mv_ioreport_destroy(mv_ioreport_ctx_t *ctx);
bool mv_ioreport_sample(mv_ioreport_ctx_t *ctx, mv_ioreport_sample_t *out_sample);

// ---------------------------------------------------------------------------
// 8. Hardware PMU Counters (kpc + kperfdata)
// ---------------------------------------------------------------------------

typedef enum {
    MV_PMU_MODE_CACHE = 0,
    MV_PMU_MODE_SOURCES = 1,
    MV_PMU_MODE_PIPELINE = 2,
    MV_PMU_MODE_ALL_MUX = 3,
    MV_PMU_MODE_SME = 4,
} mv_pmu_mode_t;

typedef struct mv_pmu_ctx mv_pmu_ctx_t;

typedef struct {
    uint32_t core_index;
    uint64_t cycles;
    uint64_t instructions;
    double cache_duration_sec;
    uint64_t cache_instructions;
    uint64_t l1d_accesses;
    uint64_t l1d_misses;
    uint64_t l1i_accesses;
    uint64_t l1i_misses;
    uint64_t l2_accesses;
    uint64_t l2_misses;
    double sources_duration_sec;
    uint64_t memsys_loads;
    uint64_t pipeline_instructions;
    uint64_t branches;
    uint64_t branch_mispredicts;
    uint64_t tlb_d_misses;
    uint64_t tlb_i_misses;
    uint64_t stall_frontend;
    uint64_t stall_backend;
} mv_pmu_core_delta_t;

typedef struct {
    bool valid;
    bool is_root;
    int32_t mode;
    int32_t active_group; // 0=cache, 1=sources, 2=pipeline
    double sample_duration_sec;
    uint32_t core_count;
    char db_name[64];
    char error_message[192];

    // Latest tick core throughput
    uint64_t cycles;
    uint64_t instructions;

    // Cache Hierarchy (Group 0) — with its own matched window & denominators
    double cache_duration_sec;
    uint64_t cache_cycles;
    uint64_t cache_instructions;
    uint64_t l1d_accesses;
    uint64_t l1d_misses;
    uint64_t l1d_writebacks;
    uint64_t l1i_accesses;
    uint64_t l1i_misses;
    uint64_t l2_accesses;
    uint64_t l2_misses;
    bool has_cache_group;

    // Load Data Sources & Coherency (Group 1) — with its own matched window
    double sources_duration_sec;
    uint64_t sources_cycles;
    uint64_t sources_instructions;
    uint64_t ld_src_store_fwd;
    uint64_t ld_src_pl2;
    uint64_t ld_src_shared_l2;
    uint64_t ld_src_same_cluster;
    uint64_t ld_src_other_cluster;
    uint64_t ld_src_memsys_dram;
    uint64_t atomic_contention_fails;
    bool has_sources_group;

    // Pipeline, Branches & TLB (Group 2) — with its own matched window
    double pipeline_duration_sec;
    uint64_t pipeline_cycles;
    uint64_t pipeline_instructions;
    uint64_t branches;
    uint64_t branch_mispredicts;
    uint64_t tlb_d_misses;
    uint64_t tlb_i_misses;
    uint64_t l2_tlb_d_misses;
    uint64_t stall_frontend;
    uint64_t stall_backend;
    uint64_t inst_ldst;
    uint64_t inst_simd;
    uint64_t inst_sme;
    bool has_pipeline_group;

    // SME2 Matrix Engine (Group 3) — with its own matched window
    double sme_duration_sec;
    uint64_t sme_cycles;
    uint64_t sme_instructions;
    uint64_t sme_alu_inst;
    uint64_t sme_ld_inst;
    uint64_t sme_st_inst;
    uint64_t sme_int_uops;
    uint64_t sme_sm_enables;
    uint64_t sme_core_wait_cycles;
    uint64_t sme_ld_blocked;
    uint64_t sme_xpg_uops;
    bool has_sme_group;

    // Per-core deltas
    mv_pmu_core_delta_t cores[MV_MAX_CORES];
} mv_pmu_sample_t;

bool mv_pmu_is_root(void);
uint32_t mv_pmu_available_event_count(char *out_db_name, size_t name_len);
mv_pmu_ctx_t *mv_pmu_create(mv_pmu_mode_t mode, char *out_err, size_t err_len);
bool mv_pmu_set_mode(mv_pmu_ctx_t *ctx, mv_pmu_mode_t mode, char *out_err, size_t err_len);
void mv_pmu_destroy(mv_pmu_ctx_t *ctx);
bool mv_pmu_sample(mv_pmu_ctx_t *ctx, mv_pmu_sample_t *out_sample);

// ---------------------------------------------------------------------------
// 9. Process Table (Activity Monitor + Per-Process Hardware IPC)
// ---------------------------------------------------------------------------

typedef struct {
    int32_t pid;
    int32_t ppid;
    uint32_t uid;
    char name[64];
    char user[48];
    char path[256];
    int32_t thread_count;
    uint64_t user_time_ns;
    uint64_t system_time_ns;
    uint64_t phys_footprint_bytes;
    uint64_t rss_bytes;
    uint64_t virtual_bytes;
    uint64_t wired_bytes;
    uint64_t disk_read_bytes;
    uint64_t disk_write_bytes;
    uint64_t instructions;
    uint64_t cycles;
    uint64_t pageins;
    uint64_t idle_wakeups;
    uint64_t interrupt_wakeups;
    int32_t open_fd_count;
    int32_t mach_port_count;
    uint64_t billed_system_time_ns;
    bool rusage_valid;
} mv_process_info_t;

// Returns number of processes written (up to max_count)
uint32_t mv_sample_processes(mv_process_info_t *out_procs, uint32_t max_count);

// ---------------------------------------------------------------------------
// 10. Thermals, Fans & Full Power Rails (AppleSMC + IOPM)
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t index;
    double current_rpm;
    double target_rpm;
    double min_rpm;
    double max_rpm;
} mv_fan_info_t;

typedef struct {
    char key[8];
    char label[48];
    char category[24]; // "CPU / SoC", "GPU", "NAND / SSD", "Memory / VR", "Power", "Board"
    double celsius;
} mv_temp_sensor_t;

typedef struct {
    char key[8];
    char label[48];
    double watts;
} mv_power_rail_t;

typedef struct {
    bool valid;
    uint32_t fan_count;
    mv_fan_info_t fans[MV_MAX_FANS];
    uint32_t temp_count;
    mv_temp_sensor_t temps[MV_MAX_TEMP_SENSORS];
    uint32_t rail_count;
    mv_power_rail_t rails[MV_MAX_POWER_RAILS];
    double cpu_max_temp_c;
    double gpu_max_temp_c;
    double nand_max_temp_c;
    double board_avg_temp_c;
    int32_t cpu_speed_limit_pct; // IOPMCopyCPUPowerStatus (100 = nominal)
    int32_t cpu_scheduler_limit_pct;
} mv_smc_telemetry_t;

bool mv_sample_smc_telemetry(mv_smc_telemetry_t *out_smc);

// ---------------------------------------------------------------------------
// 11. NVMe SSD SMART Health & Wear
// ---------------------------------------------------------------------------

typedef struct {
    char device_name[64];
    double temperature_c;
    uint32_t available_spare_pct;
    uint32_t available_spare_threshold_pct;
    uint32_t percentage_used;
    uint64_t bytes_read_lifetime;
    uint64_t bytes_written_lifetime;
    uint64_t host_read_commands;
    uint64_t host_write_commands;
    uint64_t power_cycles;
    uint64_t power_on_hours;
    uint64_t unsafe_shutdowns;
    uint64_t media_errors;
    uint8_t critical_warning;
    bool valid;
} mv_nvme_smart_t;

uint32_t mv_sample_nvme_smart(mv_nvme_smart_t *out_smart, uint32_t max_count);

// ---------------------------------------------------------------------------
// 12. Wi-Fi PHY Radio, Per-Process Network & Active Sockets
// ---------------------------------------------------------------------------

typedef struct {
    bool connected;
    char interface_name[32];
    char ssid[64];
    char security[32];
    int32_t rssi_dbm;
    int32_t noise_dbm;
    int32_t snr_db;
    double tx_rate_mbps;
    int32_t channel;
    char band[16];       // "2.4 GHz", "5 GHz", "6 GHz"
    int32_t channel_width_mhz;
} mv_wifi_status_t;

typedef struct {
    int32_t pid;
    char name[64];
    uint64_t rx_bytes;
    uint64_t tx_bytes;
    uint64_t rx_packets;
    uint64_t tx_packets;
} mv_net_proc_t;

typedef struct {
    int32_t pid;
    char process_name[64];
    char proto[8];       // "TCP", "TCP6", "UDP", "UDP6"
    char state[20];      // "ESTABLISHED", "LISTEN", "TIME_WAIT", etc.
    char local_addr[64];
    uint16_t local_port;
    char remote_addr[64];
    uint16_t remote_port;
} mv_socket_info_t;

bool mv_sample_wifi(mv_wifi_status_t *out_wifi);
typedef struct mv_nstat_ctx mv_nstat_ctx_t;
mv_nstat_ctx_t *mv_nstat_create(void);
void mv_nstat_destroy(mv_nstat_ctx_t *ctx);
uint32_t mv_nstat_sample(mv_nstat_ctx_t *ctx, mv_net_proc_t *out_procs, uint32_t max_count);
uint32_t mv_sample_sockets(mv_socket_info_t *out_sockets, uint32_t max_count);

// ---------------------------------------------------------------------------
// 13. Kernel Scheduler, Syscalls & Context Switches
// ---------------------------------------------------------------------------

typedef struct {
    bool valid;
    uint64_t context_switches;
    uint64_t mach_syscalls;
    uint64_t unix_syscalls;
    uint64_t page_faults;
    uint32_t runnable_threads;
} mv_kernel_activity_t;

bool mv_sample_kernel_activity(mv_kernel_activity_t *out_kern);

// ---------------------------------------------------------------------------
// 14. Live CoreAudio Devices & Active Audio Processes (zero-root)
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t device_id;
    char name[96];
    char transport[24];
    bool is_default_output;
    bool is_default_input;
    bool is_running;
    bool has_output;
    bool has_input;
    double nominal_sample_rate_hz;
    double actual_sample_rate_hz;
    uint32_t channels;
    uint32_t bits_per_channel;
    uint32_t buffer_frames;
    uint32_t latency_frames;
    uint32_t safety_offset_frames;
    double total_latency_ms;
    double pcm_bitrate_bps;
} mv_audio_device_t;

typedef struct {
    int32_t pid;
    char name[64];
    bool is_running_output;
    bool is_running_input;
} mv_audio_proc_t;

typedef struct {
    bool valid;
    uint32_t device_count;
    mv_audio_device_t devices[MV_MAX_AUDIO_DEVICES];
    uint32_t active_proc_count;
    mv_audio_proc_t active_procs[MV_MAX_AUDIO_PROCS];
} mv_coreaudio_snapshot_t;

bool mv_sample_coreaudio(mv_coreaudio_snapshot_t *out_snap);

// ---------------------------------------------------------------------------
// 15. Battery & Charger Hardware Telemetry (AppleSmartBattery + IOPowerSources)
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t bank_index;
    double voltage_v;
    uint32_t qmax_mah;
    uint32_t present_dod_pct;
    uint32_t weighted_ra_mohm;
    int32_t cell_current_ma;
    bool has_cell_current;
} mv_battery_cell_t;

typedef struct {
    bool valid;
    bool has_battery;
    bool external_connected;
    bool external_charge_capable;
    bool is_charging;
    bool fully_charged;
    bool at_critical_level;
    bool optimized_charging_engaged;

    // Charge & Capacity
    int32_t charge_percent;
    double raw_charge_percent;
    int32_t current_capacity_mah;
    int32_t max_capacity_mah;
    int32_t nominal_capacity_mah;
    int32_t design_capacity_mah;
    double health_percent;
    double nominal_health_percent;
    double nominal_pack_voltage_v;
    double current_energy_wh;
    double max_energy_wh;
    double design_energy_wh;

    // Time Estimates (-1 if unknown / calculating)
    int32_t time_remaining_minutes;
    int32_t avg_time_to_empty_minutes;
    int32_t avg_time_to_full_minutes;

    // Live Electrical & Power Flow
    double voltage_v;
    int32_t amperage_ma;
    double battery_power_watts;
    double system_power_in_watts;
    double system_load_watts;
    double system_voltage_in_v;
    double system_current_in_ma;
    double adapter_efficiency_loss_watts;
    bool has_power_telemetry;

    // Thermal
    double temperature_c;
    double virtual_temperature_c;
    double lifetime_min_temp_c;
    double lifetime_max_temp_c;
    double lifetime_avg_temp_c;

    // Lifecycle & Gas Gauge Diagnostics
    int32_t cycle_count;
    int32_t design_cycle_count;
    int32_t permanent_failure_status;
    int32_t daily_min_soc;
    int32_t daily_max_soc;
    bool has_daily_soc;
    uint64_t total_operating_minutes;
    double lifetime_min_voltage_v;
    double lifetime_max_voltage_v;
    int32_t lifetime_max_charge_ma;
    int32_t lifetime_max_discharge_ma;
    uint32_t data_flash_write_count;
    uint32_t chem_id;
    uint32_t gauge_fw_version;
    char device_name[64];
    char serial[64];
    char condition[32];

    // Power Adapter & Charger
    bool adapter_connected;
    bool adapter_is_wireless;
    int32_t adapter_watts;
    double adapter_voltage_v;
    int32_t adapter_current_ma;
    int32_t adapter_id;
    char adapter_description[64];
    double charger_voltage_v;
    int32_t charger_current_ma;
    int32_t pmu_configured_ma;
    int32_t pmu_configuration_ma;
    int32_t not_charging_reason;
    int32_t slow_charging_reason;
    int32_t charger_inhibit_reason;
    uint32_t time_thermally_limited_sec;

    // Per-Cell / Per-Bank Telemetry
    uint32_t cell_count;
    mv_battery_cell_t cells[MV_MAX_BATTERY_CELLS];
    double cell_voltage_delta_mv;
} mv_battery_telemetry_t;

bool mv_sample_battery(mv_battery_telemetry_t *out_battery);

// ---------------------------------------------------------------------------
// 16. Display Modes, USB / PCIe Device Topology & APFS Snapshots / Purgeable
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t display_id;
    char name[96];
    uint32_t pixel_width;
    uint32_t pixel_height;
    double max_refresh_hz;
    bool is_builtin;
    bool is_main;
} mv_display_info_t;

typedef struct {
    char name[96];
    char vendor[64];
    char speed_label[32];
    double speed_mbps;
    uint32_t location_id;
    uint32_t bus_power_ma;
} mv_usb_device_t;

typedef struct {
    char name[64];
    uint16_t vendor_id;
    uint16_t device_id;
    uint32_t link_gen;
    uint32_t link_width;
} mv_pcie_device_t;

typedef struct {
    uint64_t purgeable_bytes;
    uint32_t snapshot_count;
    char snapshots[MV_MAX_SNAPSHOTS][96];
} mv_storage_extra_t;

uint32_t mv_sample_displays(mv_display_info_t *out_displays, uint32_t max_count);
uint32_t mv_sample_usb_devices(mv_usb_device_t *out_usb, uint32_t max_count);
uint32_t mv_sample_pcie_devices(mv_pcie_device_t *out_pcie, uint32_t max_count);
bool mv_sample_storage_extra(mv_storage_extra_t *out_extra);

// ---------------------------------------------------------------------------
// 17. Deep Per-Process Inspector (Args, Peak Mem, Write Amp, Threads, Open FDs)
// ---------------------------------------------------------------------------

typedef struct {
    uint64_t thread_id;
    char name[64];
    double cpu_usage_pct;
    double user_time_ms;
    double system_time_ms;
    int32_t priority;
    char run_state[16];
} mv_process_thread_t;

typedef struct {
    int32_t fd;
    char kind[16];
    char path[256];
} mv_process_fd_t;

typedef struct {
    bool valid;
    int32_t pid;
    char cmdline[1024];
    uint64_t peak_memory_bytes;
    uint64_t logical_writes_bytes;
    uint64_t physical_writes_bytes;
    uint64_t interrupt_wakeups;
    uint32_t thread_count;
    mv_process_thread_t threads[MV_MAX_PROC_THREADS];
    uint32_t fd_count;
    mv_process_fd_t fds[MV_MAX_PROC_FDS];
} mv_process_detail_t;

bool mv_inspect_process(int32_t pid, mv_process_detail_t *out_detail);

#ifdef __cplusplus
}
#endif

#endif // MACVIEW_BRIDGE_H
