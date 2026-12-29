#include "MacViewBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <dlfcn.h>
#include <sys/sysctl.h>
#include <mach/mach_time.h>

// ---------------------------------------------------------------------------
// Dynamic kperf.framework & kperfdata.framework bindings
// ---------------------------------------------------------------------------

#define KPC_CLASS_FIXED_MASK        (1u << 0)
#define KPC_CLASS_CONFIGURABLE_MASK (1u << 1)
#define KPC_MAX_COUNTERS            32

typedef uint64_t kpc_config_t;

typedef struct kpep_event {
    const char *name;
    const char *description;
    const char *errata;
    const char *alias;
    const char *fallback;
    uint32_t mask;
    uint8_t number;
    uint8_t alias_num;
    uint8_t is_alias;
} kpep_event;

typedef int      (*fn_kpc_force_all_ctrs_set)(int);
typedef int      (*fn_kpc_set_counting)(uint32_t);
typedef int      (*fn_kpc_set_config)(uint32_t, kpc_config_t *);
typedef uint32_t (*fn_kpc_get_counter_count)(uint32_t);
typedef uint32_t (*fn_kpc_get_config_count)(uint32_t);
typedef int      (*fn_kpc_get_cpu_counters)(int, uint32_t, int *, uint64_t *);

typedef int (*fn_kpep_db_create)(const char *, void **);
typedef void (*fn_kpep_db_free)(void *);
typedef int (*fn_kpep_db_name)(void *, const char **);
typedef int (*fn_kpep_db_event)(void *, const char *, kpep_event **);
typedef int (*fn_kpep_db_events_count)(void *, size_t *);

typedef int (*fn_kpep_config_create)(void *, void **);
typedef void (*fn_kpep_config_free)(void *);
typedef int (*fn_kpep_config_add_event)(void *, kpep_event **, uint32_t, uint32_t *);
typedef int (*fn_kpep_config_force_counters)(void *);
typedef int (*fn_kpep_config_kpc_classes)(void *, uint32_t *);
typedef int (*fn_kpep_config_kpc_count)(void *, size_t *);
typedef int (*fn_kpep_config_kpc_map)(void *, size_t *, size_t);
typedef int (*fn_kpep_config_kpc)(void *, kpc_config_t *, size_t);

typedef enum {
    SLOT_CYCLES = 0,
    SLOT_INSTRUCTIONS,
    // Group 0: Cache Hierarchy
    SLOT_L1D_ACCESS,
    SLOT_L1D_MISS,
    SLOT_L1D_WRITEBACK,
    SLOT_L1I_ACCESS,
    SLOT_L1I_MISS,
    SLOT_L2_ACCESS,
    SLOT_L2_MISS,
    SLOT_MEMSYS_DRAM,
    // Group 1: Load Data Sources & Coherency
    SLOT_LD_STORE_FWD,
    SLOT_LD_PL2,
    SLOT_LD_SHARED_L2,
    SLOT_LD_SAME_CLUSTER,
    SLOT_LD_OTHER_CLUSTER,
    SLOT_ATOMIC_FAIL,
    // Group 2: Pipeline, Branches & TLB
    SLOT_BRANCHES,
    SLOT_BRANCH_MISPRED,
    SLOT_TLB_D_MISS,
    SLOT_TLB_I_MISS,
    SLOT_L2_TLB_D_MISS,
    SLOT_STALL_FRONTEND,
    SLOT_STALL_BACKEND,
    SLOT_INST_LDST,
    SLOT_INST_SIMD,
    SLOT_INST_SME,
    // Group 3: SME2 Matrix Engine
    SLOT_SME_ALU,
    SLOT_SME_LD,
    SLOT_SME_ST,
    SLOT_SME_INT_UOP,
    SLOT_SME_SM_ENABLE,
    SLOT_SME_CORE_WAIT,
    SLOT_SME_LD_BLOCKED,
    SLOT_SME_XPG,
    SLOT_COUNT
} mv_slot_t;

typedef struct {
    mv_slot_t slot;
    const char *candidates[4];
} slot_spec_t;

typedef struct {
    void *cfg;
    uint32_t classes;
    size_t reg_count;
    kpc_config_t regs[KPC_MAX_COUNTERS];
    size_t counter_map[KPC_MAX_COUNTERS];
    mv_slot_t slots[KPC_MAX_COUNTERS];
    uint32_t event_count;
    bool ready;
} pmu_group_t;

struct mv_pmu_ctx {
    void *kperf;
    void *kperfdata;
    void *db;
    char db_name[64];

    fn_kpc_force_all_ctrs_set force_all_ctrs_set;
    fn_kpc_set_counting set_counting;
    fn_kpc_set_config set_config;
    fn_kpc_get_counter_count get_counter_count;
    fn_kpc_get_config_count get_config_count;
    fn_kpc_get_cpu_counters get_cpu_counters;

    fn_kpep_db_create db_create;
    fn_kpep_db_free db_free;
    fn_kpep_db_name db_name_fn;
    fn_kpep_db_event db_event;
    fn_kpep_config_create cfg_create;
    fn_kpep_config_free cfg_free;
    fn_kpep_config_add_event cfg_add_event;
    fn_kpep_config_force_counters cfg_force;
    fn_kpep_config_kpc_classes cfg_classes;
    fn_kpep_config_kpc_count cfg_count;
    fn_kpep_config_kpc_map cfg_map;
    fn_kpep_config_kpc cfg_kpc;

    mv_pmu_mode_t mode;
    uint32_t core_count;
    uint32_t counters_per_cpu;
    int active_group; // 0, 1, 2, 3
    pmu_group_t groups[4];

    uint64_t *prev_raw;
    uint64_t *curr_raw;
    size_t raw_len;
    bool has_prev;
    uint64_t prev_time_ns;

    // Composite sample holding each group's latest clean deltas + matched durations/denominators
    mv_pmu_sample_t cached;
};

static uint64_t pmu_now_ns(void) {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (uint64_t)((double)mach_absolute_time() * (double)tb.numer / (double)tb.denom);
}

bool mv_pmu_is_root(void) {
    return geteuid() == 0;
}

uint32_t mv_pmu_available_event_count(char *out_db_name, size_t name_len) {
    void *kpd = dlopen("/System/Library/PrivateFrameworks/kperfdata.framework/kperfdata", RTLD_LAZY);
    if (!kpd) return 0;
    fn_kpep_db_create db_create = (fn_kpep_db_create)dlsym(kpd, "kpep_db_create");
    fn_kpep_db_free db_free = (fn_kpep_db_free)dlsym(kpd, "kpep_db_free");
    fn_kpep_db_name db_name_fn = (fn_kpep_db_name)dlsym(kpd, "kpep_db_name");
    fn_kpep_db_events_count db_cnt = (fn_kpep_db_events_count)dlsym(kpd, "kpep_db_events_count");

    void *db = NULL;
    uint32_t count = 0;
    if (db_create && db_create(NULL, &db) == 0 && db) {
        size_t c = 0;
        if (db_cnt && db_cnt(db, &c) == 0) count = (uint32_t)c;
        const char *nm = NULL;
        if (db_name_fn && db_name_fn(db, &nm) == 0 && nm && out_db_name && name_len > 0) {
            strncpy(out_db_name, nm, name_len - 1);
            out_db_name[name_len - 1] = '\0';
        }
        if (db_free) db_free(db);
    }
    dlclose(kpd);
    return count;
}

static bool build_group(struct mv_pmu_ctx *ctx, pmu_group_t *grp, const slot_spec_t *specs, size_t spec_count) {
    memset(grp, 0, sizeof(*grp));
    if (ctx->cfg_create(ctx->db, &grp->cfg) != 0 || !grp->cfg) {
        return false;
    }
    ctx->cfg_force(grp->cfg);

    for (size_t i = 0; i < spec_count && grp->event_count < KPC_MAX_COUNTERS; i++) {
        kpep_event *ev = NULL;
        for (int c = 0; c < 4 && specs[i].candidates[c]; c++) {
            if (ctx->db_event(ctx->db, specs[i].candidates[c], &ev) == 0 && ev) {
                break;
            }
            ev = NULL;
        }
        if (!ev) continue;
        if (ctx->cfg_add_event(grp->cfg, &ev, 0, NULL) == 0) {
            grp->slots[grp->event_count++] = specs[i].slot;
        }
    }

    if (grp->event_count == 0) {
        ctx->cfg_free(grp->cfg);
        grp->cfg = NULL;
        return false;
    }

    if (ctx->cfg_classes(grp->cfg, &grp->classes) != 0 ||
        ctx->cfg_count(grp->cfg, &grp->reg_count) != 0 ||
        ctx->cfg_map(grp->cfg, grp->counter_map, sizeof(grp->counter_map)) != 0 ||
        ctx->cfg_kpc(grp->cfg, grp->regs, sizeof(grp->regs)) != 0) {
        ctx->cfg_free(grp->cfg);
        grp->cfg = NULL;
        return false;
    }

    grp->ready = true;
    return true;
}

static bool activate_group(struct mv_pmu_ctx *ctx, int group_idx, char *out_err, size_t err_len) {
    if (group_idx < 0 || group_idx >= 4 || !ctx->groups[group_idx].ready) {
        if (out_err) snprintf(out_err, err_len, "Requested PMU group %d is unavailable", group_idx);
        return false;
    }
    pmu_group_t *g = &ctx->groups[group_idx];

    ctx->set_counting(0);
    if (ctx->force_all_ctrs_set(1) != 0) {
        if (out_err) snprintf(out_err, err_len, "kpc_force_all_ctrs_set failed (errno=%d: %s) — root required", errno, strerror(errno));
        return false;
    }

    if (ctx->set_config(g->classes, g->regs) != 0) {
        if (ctx->set_config(KPC_CLASS_CONFIGURABLE_MASK, g->regs) != 0) {
            if (out_err) snprintf(out_err, err_len, "kpc_set_config failed (errno=%d: %s)", errno, strerror(errno));
            return false;
        }
    }

    if (ctx->set_counting(g->classes) != 0) {
        if (out_err) snprintf(out_err, err_len, "kpc_set_counting failed (errno=%d: %s)", errno, strerror(errno));
        return false;
    }

    ctx->counters_per_cpu = ctx->get_counter_count(g->classes);
    size_t needed = (size_t)ctx->core_count * (size_t)ctx->counters_per_cpu;
    if (needed > ctx->raw_len) {
        free(ctx->prev_raw);
        free(ctx->curr_raw);
        ctx->prev_raw = (uint64_t *)calloc(needed, sizeof(uint64_t));
        ctx->curr_raw = (uint64_t *)calloc(needed, sizeof(uint64_t));
        ctx->raw_len = needed;
    }

    ctx->active_group = group_idx;
    ctx->has_prev = false;

    // Allow 2ms for XNU cross-CPU IPIs from kpc_set_config to settle before capturing baseline
    usleep(2000);

    int dummy_cpu = 0;
    if (ctx->prev_raw && ctx->get_cpu_counters(1, g->classes, &dummy_cpu, ctx->prev_raw) >= 0) {
        ctx->has_prev = true;
        ctx->prev_time_ns = pmu_now_ns();
    }

    return true;
}

mv_pmu_ctx_t *mv_pmu_create(mv_pmu_mode_t mode, char *out_err, size_t err_len) {
    if (out_err && err_len > 0) out_err[0] = '\0';

    if (!mv_pmu_is_root()) {
        if (out_err) snprintf(out_err, err_len, "Root privileges required for hardware kpc PMU counters");
        return NULL;
    }

    struct mv_pmu_ctx *ctx = (struct mv_pmu_ctx *)calloc(1, sizeof(struct mv_pmu_ctx));
    if (!ctx) return NULL;

    ctx->kperf = dlopen("/System/Library/PrivateFrameworks/kperf.framework/kperf", RTLD_LAZY);
    ctx->kperfdata = dlopen("/System/Library/PrivateFrameworks/kperfdata.framework/kperfdata", RTLD_LAZY);
    if (!ctx->kperf || !ctx->kperfdata) {
        if (out_err) snprintf(out_err, err_len, "Failed to load kperf/kperfdata private frameworks");
        mv_pmu_destroy(ctx);
        return NULL;
    }

    ctx->force_all_ctrs_set = (fn_kpc_force_all_ctrs_set)dlsym(ctx->kperf, "kpc_force_all_ctrs_set");
    ctx->set_counting       = (fn_kpc_set_counting)dlsym(ctx->kperf, "kpc_set_counting");
    ctx->set_config         = (fn_kpc_set_config)dlsym(ctx->kperf, "kpc_set_config");
    ctx->get_counter_count  = (fn_kpc_get_counter_count)dlsym(ctx->kperf, "kpc_get_counter_count");
    ctx->get_config_count   = (fn_kpc_get_config_count)dlsym(ctx->kperf, "kpc_get_config_count");
    ctx->get_cpu_counters   = (fn_kpc_get_cpu_counters)dlsym(ctx->kperf, "kpc_get_cpu_counters");

    ctx->db_create     = (fn_kpep_db_create)dlsym(ctx->kperfdata, "kpep_db_create");
    ctx->db_free       = (fn_kpep_db_free)dlsym(ctx->kperfdata, "kpep_db_free");
    ctx->db_name_fn    = (fn_kpep_db_name)dlsym(ctx->kperfdata, "kpep_db_name");
    ctx->db_event      = (fn_kpep_db_event)dlsym(ctx->kperfdata, "kpep_db_event");
    ctx->cfg_create    = (fn_kpep_config_create)dlsym(ctx->kperfdata, "kpep_config_create");
    ctx->cfg_free      = (fn_kpep_config_free)dlsym(ctx->kperfdata, "kpep_config_free");
    ctx->cfg_add_event = (fn_kpep_config_add_event)dlsym(ctx->kperfdata, "kpep_config_add_event");
    ctx->cfg_force     = (fn_kpep_config_force_counters)dlsym(ctx->kperfdata, "kpep_config_force_counters");
    ctx->cfg_classes   = (fn_kpep_config_kpc_classes)dlsym(ctx->kperfdata, "kpep_config_kpc_classes");
    ctx->cfg_count     = (fn_kpep_config_kpc_count)dlsym(ctx->kperfdata, "kpep_config_kpc_count");
    ctx->cfg_map       = (fn_kpep_config_kpc_map)dlsym(ctx->kperfdata, "kpep_config_kpc_map");
    ctx->cfg_kpc       = (fn_kpep_config_kpc)dlsym(ctx->kperfdata, "kpep_config_kpc");

    if (!ctx->force_all_ctrs_set || !ctx->set_counting || !ctx->set_config ||
        !ctx->get_counter_count || !ctx->get_cpu_counters || !ctx->db_create ||
        !ctx->cfg_create || !ctx->cfg_add_event || !ctx->cfg_kpc) {
        if (out_err) snprintf(out_err, err_len, "Missing required kpc/kpep symbols");
        mv_pmu_destroy(ctx);
        return NULL;
    }

    if (ctx->db_create(NULL, &ctx->db) != 0 || !ctx->db) {
        if (out_err) snprintf(out_err, err_len, "kpep_db_create failed for this CPU");
        mv_pmu_destroy(ctx);
        return NULL;
    }

    const char *nm = NULL;
    if (ctx->db_name_fn && ctx->db_name_fn(ctx->db, &nm) == 0 && nm) {
        strncpy(ctx->db_name, nm, sizeof(ctx->db_name) - 1);
    }

    uint32_t ncpu = 0;
    size_t sz = sizeof(ncpu);
    sysctlbyname("hw.ncpu", &ncpu, &sz, NULL, 0);
    if (ncpu == 0) ncpu = 1;
    if (ncpu > MV_MAX_CORES) ncpu = MV_MAX_CORES;
    ctx->core_count = ncpu;

    // Group 0: Cache Hierarchy + Core IPC (narrowest mask 0x00fc added FIRST so all 10 counters fit!)
    const slot_spec_t g0_specs[] = {
        { SLOT_CYCLES,       { "FIXED_CYCLES", "CORE_ACTIVE_CYCLE", "CPU_CLK_UNHALTED.THREAD", NULL } },
        { SLOT_INSTRUCTIONS, { "FIXED_INSTRUCTIONS", "INST_ALL", "INST_RETIRED.ANY", NULL } },
        { SLOT_L1D_MISS,     { "L1D_CACHE_MISS_LD_NONSPEC", "ARM_L1D_CACHE_REFILL", "L1D_CACHE_MISS_LD", NULL } },
        { SLOT_MEMSYS_DRAM,  { "LD_SRC_MEMSYS_NONSPEC", "ARM_L1D_CACHE_LMISS_RD", NULL, NULL } },
        { SLOT_L1D_ACCESS,   { "ARM_L1D_CACHE", "ARM_MEM_ACCESS", "L1D_TLB_ACCESS", NULL } },
        { SLOT_L1D_WRITEBACK,{ "L1D_CACHE_WRITEBACK", "L1D_CACHE_MISS_ST_NONSPEC", NULL, NULL } },
        { SLOT_L1I_ACCESS,   { "ARM_L1I_CACHE", NULL, NULL, NULL } },
        { SLOT_L1I_MISS,     { "L1I_CACHE_MISS_DEMAND", NULL, NULL, NULL } },
        { SLOT_L2_ACCESS,    { "PL2_CACHE_ACCESS", "LD_SRC_LL_CACHE_NONSPEC", NULL, NULL } },
        { SLOT_L2_MISS,      { "PL2_CACHE_MISS", NULL, NULL, NULL } },
    };

    // Group 1: Load Data Sources & Coherency + TLB (0x00fc events first, then 0x03fc)
    const slot_spec_t g1_specs[] = {
        { SLOT_CYCLES,           { "FIXED_CYCLES", "CORE_ACTIVE_CYCLE", NULL, NULL } },
        { SLOT_INSTRUCTIONS,     { "FIXED_INSTRUCTIONS", "INST_ALL", NULL, NULL } },
        { SLOT_LD_STORE_FWD,     { "LD_SRC_STORE_NONSPEC", NULL, NULL, NULL } },
        { SLOT_LD_PL2,           { "LD_SRC_PL2_CACHE_NONSPEC", NULL, NULL, NULL } },
        { SLOT_LD_SHARED_L2,     { "LD_SRC_LL_CACHE_NONSPEC", NULL, NULL, NULL } },
        { SLOT_LD_SAME_CLUSTER,  { "LD_SRC_CORE_SAMECLUSTER_NONSPEC", NULL, NULL, NULL } },
        { SLOT_LD_OTHER_CLUSTER, { "LD_SRC_OTHERCLUSTER_NONSPEC", NULL, NULL, NULL } },
        { SLOT_MEMSYS_DRAM,      { "LD_SRC_MEMSYS_NONSPEC", NULL, NULL, NULL } },
        { SLOT_ATOMIC_FAIL,      { "ATOMIC_OR_EXCLUSIVE_FAIL", NULL, NULL, NULL } },
        { SLOT_L2_TLB_D_MISS,    { "L2_TLB_MISS_DATA", "L1D_TLB_MISS_NONSPEC", NULL, NULL } },
    };

    // Group 2: Pipeline, Branches, TLB & Instruction Mix (0x00fc events first, then 0x03fc MAP_LDST/SIMD_UOP)
    const slot_spec_t g2_specs[] = {
        { SLOT_CYCLES,         { "FIXED_CYCLES", "CORE_ACTIVE_CYCLE", NULL, NULL } },
        { SLOT_INSTRUCTIONS,   { "FIXED_INSTRUCTIONS", "INST_ALL", NULL, NULL } },
        { SLOT_BRANCHES,       { "INST_BRANCH", "ARM_BR_PRED", NULL, NULL } },
        { SLOT_BRANCH_MISPRED, { "BRANCH_MISPRED_NONSPEC", "ARM_BR_MIS_PRED", NULL, NULL } },
        { SLOT_TLB_D_MISS,     { "L1D_TLB_MISS_NONSPEC", "L1D_TLB_MISS", NULL, NULL } },
        { SLOT_TLB_I_MISS,     { "L1I_TLB_MISS_DEMAND", NULL, NULL, NULL } },
        { SLOT_STALL_FRONTEND, { "ARM_STALL_FRONTEND", "MAP_DISPATCH_BUBBLE", NULL, NULL } },
        { SLOT_STALL_BACKEND,  { "ARM_STALL_BACKEND", "MAP_STALL_DISPATCH", NULL, NULL } },
        { SLOT_INST_LDST,      { "MAP_LDST_UOP", "INST_LDST", NULL, NULL } },
        { SLOT_INST_SIMD,      { "MAP_SIMD_UOP", "INST_SIMD_ALU_VEC", "INST_SIMD_ALU", NULL } },
    };

    // Group 3: Apple Silicon SME / SME2 Matrix Engine (0x00fc events first, then 0x03fc)
    const slot_spec_t g3_specs[] = {
        { SLOT_CYCLES,         { "FIXED_CYCLES", "CORE_ACTIVE_CYCLE", NULL, NULL } },
        { SLOT_INSTRUCTIONS,   { "FIXED_INSTRUCTIONS", "INST_ALL", NULL, NULL } },
        { SLOT_SME_ALU,        { "INST_SME_ENGINE_ALU", NULL, NULL, NULL } },
        { SLOT_SME_LD,         { "INST_SME_ENGINE_LD", NULL, NULL, NULL } },
        { SLOT_SME_ST,         { "INST_SME_ENGINE_ST", NULL, NULL, NULL } },
        { SLOT_SME_INT_UOP,    { "MAP_INT_SME_UOP", NULL, NULL, NULL } },
        { SLOT_SME_SM_ENABLE,  { "SME_ENGINE_SM_ENABLE", NULL, NULL, NULL } },
        { SLOT_SME_CORE_WAIT,  { "CORE_WAITING_SME_ENGINE_CYCLE", NULL, NULL, NULL } },
        { SLOT_SME_LD_BLOCKED, { "LD_BLOCKED_BY_SME_LDST", NULL, NULL, NULL } },
        { SLOT_SME_XPG,        { "LDST_SME_XPG_UOP", NULL, NULL, NULL } },
    };

    build_group(ctx, &ctx->groups[0], g0_specs, sizeof(g0_specs) / sizeof(g0_specs[0]));
    build_group(ctx, &ctx->groups[1], g1_specs, sizeof(g1_specs) / sizeof(g1_specs[0]));
    build_group(ctx, &ctx->groups[2], g2_specs, sizeof(g2_specs) / sizeof(g2_specs[0]));
    // Only mark Group 3 ready if at least one SME-specific event resolved (> 2 fixed events)
    if (build_group(ctx, &ctx->groups[3], g3_specs, sizeof(g3_specs) / sizeof(g3_specs[0])) &&
        ctx->groups[3].event_count <= 2) {
        ctx->groups[3].ready = false;
    }

    ctx->mode = mode;
    int initial_group = (mode == MV_PMU_MODE_ALL_MUX) ? 0
                      : (mode == MV_PMU_MODE_SME) ? 3 : (int)mode;
    if (!ctx->groups[initial_group].ready) initial_group = 0;

    if (!activate_group(ctx, initial_group, out_err, err_len)) {
        mv_pmu_destroy(ctx);
        return NULL;
    }

    return ctx;
}

bool mv_pmu_set_mode(mv_pmu_ctx_t *ctx, mv_pmu_mode_t mode, char *out_err, size_t err_len) {
    if (!ctx) return false;
    ctx->mode = mode;
    memset(&ctx->cached, 0, sizeof(ctx->cached));
    int target = (mode == MV_PMU_MODE_ALL_MUX) ? 0
               : (mode == MV_PMU_MODE_SME) ? 3 : (int)mode;
    if (target != ctx->active_group) {
        return activate_group(ctx, target, out_err, err_len);
    }
    return true;
}

void mv_pmu_destroy(mv_pmu_ctx_t *ctx) {
    if (!ctx) return;
    if (ctx->set_counting) ctx->set_counting(0);
    if (ctx->force_all_ctrs_set) ctx->force_all_ctrs_set(0);
    for (int i = 0; i < 4; i++) {
        if (ctx->groups[i].cfg && ctx->cfg_free) {
            ctx->cfg_free(ctx->groups[i].cfg);
        }
    }
    if (ctx->db && ctx->db_free) ctx->db_free(ctx->db);
    free(ctx->prev_raw);
    free(ctx->curr_raw);
    if (ctx->kperf) dlclose(ctx->kperf);
    if (ctx->kperfdata) dlclose(ctx->kperfdata);
    free(ctx);
}

// Compute a clean, overflow-safe per-core counter delta for interval `dt`.
// On macOS XNU kpc, counters are 64-bit kernel-accumulated totals. A real 48-bit wrap
// takes >1.5 hours at 5 GHz, so `curr < prev` during a short sample window is ALWAYS
// a counter reset (group switch / core C-state transition) — NEVER a 2^48 wraparound!
// Similarly, if a sleeping core reported prev==0 and wakes up returning a huge cumulative
// value (> physical core ceiling), discard the discontinuity cleanly as 0.
static uint64_t safe_core_delta(uint64_t curr, uint64_t prev, double dt, mv_slot_t slot) {
    if (curr < prev) {
        return 0;
    }
    uint64_t delta = curr - prev;

    // Physical per-core event ceiling per second:
    // Fixed cycles <= ~7 GHz, retired instructions <= ~40 GIPS, any single microarch event <= ~30 G/s
    double max_rate_per_sec = (slot == SLOT_CYCLES) ? 8.0e9
                            : (slot == SLOT_INSTRUCTIONS) ? 45.0e9
                            : 35.0e9;
    uint64_t max_plausible = (uint64_t)(max_rate_per_sec * (dt > 0.05 ? dt : 0.05));
    if (delta > max_plausible) {
        return 0;
    }

    // If baseline was 0 (core asleep/uninitialized during kpc_set_config), reject suspiciously huge jumps
    // that look like stale lifetime cumulative counts rather than 1 tick of real activity.
    if (prev == 0 && delta > (uint64_t)(4.0e9 * (dt > 0.05 ? dt : 0.05))) {
        return 0;
    }

    return delta;
}

static void assign_slot_agg(mv_pmu_sample_t *s, mv_slot_t slot, uint64_t delta) {
    switch (slot) {
        case SLOT_CYCLES:           s->cycles += delta; break;
        case SLOT_INSTRUCTIONS:     s->instructions += delta; break;
        case SLOT_L1D_ACCESS:       s->l1d_accesses += delta; break;
        case SLOT_L1D_MISS:         s->l1d_misses += delta; break;
        case SLOT_L1D_WRITEBACK:    s->l1d_writebacks += delta; break;
        case SLOT_L1I_ACCESS:       s->l1i_accesses += delta; break;
        case SLOT_L1I_MISS:         s->l1i_misses += delta; break;
        case SLOT_L2_ACCESS:        s->l2_accesses += delta; break;
        case SLOT_L2_MISS:          s->l2_misses += delta; break;
        case SLOT_MEMSYS_DRAM:      s->ld_src_memsys_dram += delta; break;
        case SLOT_LD_STORE_FWD:     s->ld_src_store_fwd += delta; break;
        case SLOT_LD_PL2:           s->ld_src_pl2 += delta; break;
        case SLOT_LD_SHARED_L2:     s->ld_src_shared_l2 += delta; break;
        case SLOT_LD_SAME_CLUSTER:  s->ld_src_same_cluster += delta; break;
        case SLOT_LD_OTHER_CLUSTER: s->ld_src_other_cluster += delta; break;
        case SLOT_ATOMIC_FAIL:      s->atomic_contention_fails += delta; break;
        case SLOT_BRANCHES:         s->branches += delta; break;
        case SLOT_BRANCH_MISPRED:   s->branch_mispredicts += delta; break;
        case SLOT_TLB_D_MISS:       s->tlb_d_misses += delta; break;
        case SLOT_TLB_I_MISS:       s->tlb_i_misses += delta; break;
        case SLOT_L2_TLB_D_MISS:    s->l2_tlb_d_misses += delta; break;
        case SLOT_STALL_FRONTEND:   s->stall_frontend += delta; break;
        case SLOT_STALL_BACKEND:    s->stall_backend += delta; break;
        case SLOT_INST_LDST:        s->inst_ldst += delta; break;
        case SLOT_INST_SIMD:        s->inst_simd += delta; break;
        case SLOT_INST_SME:         s->inst_sme += delta; break;
        case SLOT_SME_ALU:          s->sme_alu_inst += delta; break;
        case SLOT_SME_LD:           s->sme_ld_inst += delta; break;
        case SLOT_SME_ST:           s->sme_st_inst += delta; break;
        case SLOT_SME_INT_UOP:      s->sme_int_uops += delta; break;
        case SLOT_SME_SM_ENABLE:    s->sme_sm_enables += delta; break;
        case SLOT_SME_CORE_WAIT:    s->sme_core_wait_cycles += delta; break;
        case SLOT_SME_LD_BLOCKED:   s->sme_ld_blocked += delta; break;
        case SLOT_SME_XPG:          s->sme_xpg_uops += delta; break;
        default: break;
    }
}

static void assign_slot_core(mv_pmu_core_delta_t *c, mv_slot_t slot, uint64_t delta) {
    switch (slot) {
        case SLOT_CYCLES:         c->cycles = delta; break;
        case SLOT_INSTRUCTIONS:   c->instructions = delta; break;
        case SLOT_L1D_ACCESS:     c->l1d_accesses = delta; break;
        case SLOT_L1D_MISS:       c->l1d_misses = delta; break;
        case SLOT_L1I_ACCESS:     c->l1i_accesses = delta; break;
        case SLOT_L1I_MISS:       c->l1i_misses = delta; break;
        case SLOT_L2_ACCESS:      c->l2_accesses = delta; break;
        case SLOT_L2_MISS:        c->l2_misses = delta; break;
        case SLOT_MEMSYS_DRAM:    c->memsys_loads = delta; break;
        case SLOT_BRANCHES:       c->branches = delta; break;
        case SLOT_BRANCH_MISPRED: c->branch_mispredicts = delta; break;
        case SLOT_TLB_D_MISS:     c->tlb_d_misses = delta; break;
        case SLOT_TLB_I_MISS:     c->tlb_i_misses = delta; break;
        case SLOT_STALL_FRONTEND: c->stall_frontend = delta; break;
        case SLOT_STALL_BACKEND:  c->stall_backend = delta; break;
        default: break;
    }
}

bool mv_pmu_sample(mv_pmu_ctx_t *ctx, mv_pmu_sample_t *out) {
    if (!ctx || !out) return false;
    pmu_group_t *g = &ctx->groups[ctx->active_group];
    if (!g->ready || !ctx->curr_raw || !ctx->prev_raw) return false;

    int dummy_cpu = 0;
    if (ctx->get_cpu_counters(1, g->classes, &dummy_cpu, ctx->curr_raw) < 0) {
        snprintf(out->error_message, sizeof(out->error_message),
                 "kpc_get_cpu_counters failed (errno=%d: %s)", errno, strerror(errno));
        return false;
    }
    uint64_t now_ns = pmu_now_ns();

    if (!ctx->has_prev) {
        memcpy(ctx->prev_raw, ctx->curr_raw, ctx->raw_len * sizeof(uint64_t));
        ctx->prev_time_ns = now_ns;
        ctx->has_prev = true;
        return false;
    }

    double dt = (double)(now_ns - ctx->prev_time_ns) * 1e-9;
    if (dt < 0.02) dt = 0.02;

    mv_pmu_sample_t fresh;
    memset(&fresh, 0, sizeof(fresh));
    fresh.valid = true;
    fresh.is_root = true;
    fresh.mode = (int32_t)ctx->mode;
    fresh.active_group = ctx->active_group;
    fresh.sample_duration_sec = dt;
    fresh.core_count = ctx->core_count;
    strncpy(fresh.db_name, ctx->db_name, sizeof(fresh.db_name) - 1);

    for (uint32_t core = 0; core < ctx->core_count; core++) {
        fresh.cores[core].core_index = core;
        size_t base = (size_t)core * (size_t)ctx->counters_per_cpu;

        // First read fixed cycles & instructions for this core so we can enforce
        // hard physical invariants on every configurable counter on this core.
        uint64_t core_cycles = 0;
        uint64_t core_inst = 0;
        for (uint32_t e = 0; e < g->event_count; e++) {
            size_t idx = base + g->counter_map[e];
            if (idx >= ctx->raw_len) continue;
            if (g->slots[e] == SLOT_CYCLES) {
                core_cycles = safe_core_delta(ctx->curr_raw[idx], ctx->prev_raw[idx], dt, SLOT_CYCLES);
            } else if (g->slots[e] == SLOT_INSTRUCTIONS) {
                core_inst = safe_core_delta(ctx->curr_raw[idx], ctx->prev_raw[idx], dt, SLOT_INSTRUCTIONS);
            }
        }

        // If a core had 0 active cycles in this window (asleep/idle), any configurable
        // counter jump is a stale shadow/C-state artifact — skip configurable slots for this core.
        fresh.cycles += core_cycles;
        fresh.instructions += core_inst;
        fresh.cores[core].cycles = core_cycles;
        fresh.cores[core].instructions = core_inst;
        if (core_cycles == 0) {
            continue;
        }

        for (uint32_t e = 0; e < g->event_count; e++) {
            mv_slot_t slot = g->slots[e];
            if (slot == SLOT_CYCLES || slot == SLOT_INSTRUCTIONS) continue;
            size_t idx = base + g->counter_map[e];
            if (idx >= ctx->raw_len) continue;
            uint64_t d = safe_core_delta(ctx->curr_raw[idx], ctx->prev_raw[idx], dt, slot);

            // Physical per-core invariants:
            // 1) Cycle-based stall counters CANNOT exceed that core's active cycles!
            //    If a core reports stall > cycles (e.g. counter reset / race), reject that glitchy core sample.
            if (slot == SLOT_STALL_FRONTEND || slot == SLOT_STALL_BACKEND) {
                if (d > core_cycles + (core_cycles / 20)) {
                    d = 0;
                } else if (d > core_cycles) {
                    d = core_cycles;
                }
            } else {
                // 2) No single microarch event can exceed 12x a core's active cycles
                uint64_t max_from_cycles = core_cycles * 12ULL;
                if (max_from_cycles > 0 && d > max_from_cycles) {
                    d = 0;
                }
            }

            assign_slot_agg(&fresh, slot, d);
            assign_slot_core(&fresh.cores[core], slot, d);
        }

        // 3) Per-core subset sanity: misses/mispredicts cannot exceed accesses/branches
        if (fresh.cores[core].l1d_accesses > 0 && fresh.cores[core].l1d_misses > fresh.cores[core].l1d_accesses) {
            fresh.l1d_misses -= (fresh.cores[core].l1d_misses - fresh.cores[core].l1d_accesses);
            fresh.cores[core].l1d_misses = fresh.cores[core].l1d_accesses;
        }
        if (fresh.cores[core].l1i_accesses > 0 && fresh.cores[core].l1i_misses > fresh.cores[core].l1i_accesses) {
            fresh.l1i_misses -= (fresh.cores[core].l1i_misses - fresh.cores[core].l1i_accesses);
            fresh.cores[core].l1i_misses = fresh.cores[core].l1i_accesses;
        }
        if (fresh.cores[core].branches > 0 && fresh.cores[core].branch_mispredicts > fresh.cores[core].branches) {
            fresh.branch_mispredicts -= (fresh.cores[core].branch_mispredicts - fresh.cores[core].branches);
            fresh.cores[core].branch_mispredicts = fresh.cores[core].branches;
        }
    }

    // Stamp matched per-group windows on fresh
    if (ctx->active_group == 0) {
        fresh.cache_duration_sec = dt;
        fresh.cache_cycles = fresh.cycles;
        fresh.cache_instructions = fresh.instructions;
        fresh.sources_duration_sec = dt; // memsys_dram also sampled in group 0
        fresh.has_cache_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            fresh.cores[c].cache_duration_sec = dt;
            fresh.cores[c].cache_instructions = fresh.cores[c].instructions;
            fresh.cores[c].sources_duration_sec = dt;
        }
    } else if (ctx->active_group == 1) {
        fresh.sources_duration_sec = dt;
        fresh.sources_cycles = fresh.cycles;
        fresh.sources_instructions = fresh.instructions;
        fresh.has_sources_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            fresh.cores[c].sources_duration_sec = dt;
        }
    } else if (ctx->active_group == 2) {
        fresh.pipeline_duration_sec = dt;
        fresh.pipeline_cycles = fresh.cycles;
        fresh.pipeline_instructions = fresh.instructions;
        fresh.has_pipeline_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            fresh.cores[c].pipeline_instructions = fresh.cores[c].instructions;
        }
    } else if (ctx->active_group == 3) {
        fresh.sme_duration_sec = dt;
        fresh.sme_cycles = fresh.cycles;
        fresh.sme_instructions = fresh.instructions;
        fresh.has_sme_group = true;
    }

    // Update cached composite so ALL_MUX mode presents consistent per-group windows!
    ctx->cached.valid = true;
    ctx->cached.is_root = true;
    ctx->cached.mode = (int32_t)ctx->mode;
    ctx->cached.active_group = ctx->active_group;
    ctx->cached.sample_duration_sec = dt;
    ctx->cached.core_count = ctx->core_count;
    strncpy(ctx->cached.db_name, ctx->db_name, sizeof(ctx->cached.db_name) - 1);

    ctx->cached.cycles = fresh.cycles;
    ctx->cached.instructions = fresh.instructions;

    if (ctx->active_group == 0) {
        ctx->cached.cache_duration_sec = dt;
        ctx->cached.cache_cycles = fresh.cycles;
        ctx->cached.cache_instructions = fresh.instructions;
        ctx->cached.l1d_accesses = fresh.l1d_accesses;
        ctx->cached.l1d_misses = fresh.l1d_misses;
        ctx->cached.l1d_writebacks = fresh.l1d_writebacks;
        ctx->cached.l1i_accesses = fresh.l1i_accesses;
        ctx->cached.l1i_misses = fresh.l1i_misses;
        ctx->cached.l2_accesses = fresh.l2_accesses;
        ctx->cached.l2_misses = fresh.l2_misses;
        if (!ctx->cached.has_sources_group) {
            ctx->cached.ld_src_memsys_dram = fresh.ld_src_memsys_dram;
            ctx->cached.sources_duration_sec = dt;
        }
        ctx->cached.has_cache_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            ctx->cached.cores[c].core_index = c;
            ctx->cached.cores[c].cycles = fresh.cores[c].cycles;
            ctx->cached.cores[c].instructions = fresh.cores[c].instructions;
            ctx->cached.cores[c].cache_duration_sec = dt;
            ctx->cached.cores[c].cache_instructions = fresh.cores[c].instructions;
            ctx->cached.cores[c].l1d_accesses = fresh.cores[c].l1d_accesses;
            ctx->cached.cores[c].l1d_misses = fresh.cores[c].l1d_misses;
            ctx->cached.cores[c].l1i_accesses = fresh.cores[c].l1i_accesses;
            ctx->cached.cores[c].l1i_misses = fresh.cores[c].l1i_misses;
            ctx->cached.cores[c].l2_accesses = fresh.cores[c].l2_accesses;
            ctx->cached.cores[c].l2_misses = fresh.cores[c].l2_misses;
            if (!ctx->cached.has_sources_group) {
                ctx->cached.cores[c].memsys_loads = fresh.cores[c].memsys_loads;
                ctx->cached.cores[c].sources_duration_sec = dt;
            }
        }
    } else if (ctx->active_group == 1) {
        ctx->cached.sources_duration_sec = dt;
        ctx->cached.sources_cycles = fresh.cycles;
        ctx->cached.sources_instructions = fresh.instructions;
        ctx->cached.ld_src_store_fwd = fresh.ld_src_store_fwd;
        ctx->cached.ld_src_pl2 = fresh.ld_src_pl2;
        ctx->cached.ld_src_shared_l2 = fresh.ld_src_shared_l2;
        ctx->cached.ld_src_same_cluster = fresh.ld_src_same_cluster;
        ctx->cached.ld_src_other_cluster = fresh.ld_src_other_cluster;
        ctx->cached.ld_src_memsys_dram = fresh.ld_src_memsys_dram;
        ctx->cached.atomic_contention_fails = fresh.atomic_contention_fails;
        ctx->cached.l2_tlb_d_misses = fresh.l2_tlb_d_misses;
        ctx->cached.has_sources_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            ctx->cached.cores[c].core_index = c;
            ctx->cached.cores[c].cycles = fresh.cores[c].cycles;
            ctx->cached.cores[c].instructions = fresh.cores[c].instructions;
            ctx->cached.cores[c].sources_duration_sec = dt;
            ctx->cached.cores[c].memsys_loads = fresh.cores[c].memsys_loads;
        }
    } else if (ctx->active_group == 2) {
        ctx->cached.pipeline_duration_sec = dt;
        ctx->cached.pipeline_cycles = fresh.cycles;
        ctx->cached.pipeline_instructions = fresh.instructions;
        ctx->cached.branches = fresh.branches;
        ctx->cached.branch_mispredicts = fresh.branch_mispredicts;
        ctx->cached.tlb_d_misses = fresh.tlb_d_misses;
        ctx->cached.tlb_i_misses = fresh.tlb_i_misses;
        ctx->cached.stall_frontend = fresh.stall_frontend;
        ctx->cached.stall_backend = fresh.stall_backend;
        ctx->cached.inst_ldst = fresh.inst_ldst;
        ctx->cached.inst_simd = fresh.inst_simd;
        ctx->cached.inst_sme = fresh.inst_sme;
        ctx->cached.has_pipeline_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            ctx->cached.cores[c].core_index = c;
            ctx->cached.cores[c].cycles = fresh.cores[c].cycles;
            ctx->cached.cores[c].instructions = fresh.cores[c].instructions;
            ctx->cached.cores[c].pipeline_instructions = fresh.cores[c].instructions;
            ctx->cached.cores[c].branches = fresh.cores[c].branches;
            ctx->cached.cores[c].branch_mispredicts = fresh.cores[c].branch_mispredicts;
            ctx->cached.cores[c].tlb_d_misses = fresh.cores[c].tlb_d_misses;
            ctx->cached.cores[c].tlb_i_misses = fresh.cores[c].tlb_i_misses;
            ctx->cached.cores[c].stall_frontend = fresh.cores[c].stall_frontend;
            ctx->cached.cores[c].stall_backend = fresh.cores[c].stall_backend;
        }
    } else if (ctx->active_group == 3) {
        ctx->cached.sme_duration_sec = dt;
        ctx->cached.sme_cycles = fresh.cycles;
        ctx->cached.sme_instructions = fresh.instructions;
        ctx->cached.sme_alu_inst = fresh.sme_alu_inst;
        ctx->cached.sme_ld_inst = fresh.sme_ld_inst;
        ctx->cached.sme_st_inst = fresh.sme_st_inst;
        ctx->cached.sme_int_uops = fresh.sme_int_uops;
        ctx->cached.sme_sm_enables = fresh.sme_sm_enables;
        ctx->cached.sme_core_wait_cycles = fresh.sme_core_wait_cycles;
        ctx->cached.sme_ld_blocked = fresh.sme_ld_blocked;
        ctx->cached.sme_xpg_uops = fresh.sme_xpg_uops;
        ctx->cached.has_sme_group = true;
        for (uint32_t c = 0; c < ctx->core_count; c++) {
            ctx->cached.cores[c].core_index = c;
            ctx->cached.cores[c].cycles = fresh.cores[c].cycles;
            ctx->cached.cores[c].instructions = fresh.cores[c].instructions;
        }
    }

    if (ctx->mode == MV_PMU_MODE_ALL_MUX) {
        *out = ctx->cached;
        for (int step = 1; step <= 4; step++) {
            int next = (ctx->active_group + step) % 4;
            if (ctx->groups[next].ready) {
                char err[128] = {0};
                activate_group(ctx, next, err, sizeof(err));
                break;
            }
        }
    } else {
        *out = fresh;
        memcpy(ctx->prev_raw, ctx->curr_raw, ctx->raw_len * sizeof(uint64_t));
        ctx->prev_time_ns = now_ns;
    }

    return true;
}
