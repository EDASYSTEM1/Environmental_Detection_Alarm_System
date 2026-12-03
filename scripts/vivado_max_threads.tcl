# ============================================================================
#  scripts/vivado_max_threads.tcl
#  由 synth_1 / impl_1 子进程通过 TCL.PRE 钩子加载，避免 launch_runs 子进程
#  退回 Windows 默认 2 线程。自动探测当前 Vivado 版本允许的最大线程数并拉满。
# ============================================================================
foreach n {32 24 16 8} {
    if {![catch {set_param general.maxThreads $n}]} {
        puts "INFO: vivado_max_threads -> general.maxThreads = [get_param general.maxThreads]"
        break
    }
}
