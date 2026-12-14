# ============================================================================
#  scripts/create_project.tcl —— 一键生成 Vivado 工程
#
#  特点：支持 modules/*/rtl/ 递归扫描子目录（infra/ctrl/data/render 等）
#        以及 modules/*/assets/*.mem 资源文件、xdc/*.xdc 全部约束。
#  生成：work\sys_proj\sys_proj.xpr
# ============================================================================

proc collect_glob {dir pattern} {
    set result {}
    if {![file isdirectory $dir]} {
        return $result
    }
    foreach f [lsort [glob -nocomplain -directory $dir -types f $pattern]] {
        lappend result $f
    }
    foreach sub [lsort [glob -nocomplain -directory $dir -types d *]] {
        set result [concat $result [collect_glob $sub $pattern]]
    }
    return $result
}

set script_dir [file normalize [file dirname [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]
set proj_dir   [file join $root_dir work sys_proj]

puts "INFO: root dir = $root_dir"
puts "INFO: project  = $proj_dir"

source [file join $script_dir vivado_max_threads.tcl]
create_project -force sys_proj $proj_dir -part xc7a100tcsg324-1
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]

# ---------------------------------------------------------------------------
# MIG 7-Series DDR2 IP（Nexys A7-100T 板载 128 MiB MT47H64M16HR-25E, Native 128-bit UI）
# ---------------------------------------------------------------------------
set mig_prj [file join $script_dir mig_ddr2.prj]
if {![file exists $mig_prj]} {
    puts "ERROR: MIG 配置文件不存在：$mig_prj"
    exit 1
}
create_ip -name mig_7series -vendor xilinx.com -library ip -version 4.2 -module_name mig_ddr2
set_property -dict [list CONFIG.XML_INPUT_FILE $mig_prj] [get_ips mig_ddr2]
generate_target all [get_ips mig_ddr2]
puts "INFO: generated IP mig_ddr2 from $mig_prj"

# ---------------------------------------------------------------------------
# RTL：top/*.v（排除 *_tb.v） + common/*.v + modules/*/rtl/**/*.v
# ---------------------------------------------------------------------------
set rtl_files {}
foreach f [lsort [glob -nocomplain [file join $root_dir top *.v]]] {
    if {[string match "*_tb.v" [file tail $f]]} continue
    lappend rtl_files $f
}
foreach f [lsort [glob -nocomplain [file join $root_dir common *.v]]] {
    lappend rtl_files $f
}
foreach d [lsort [glob -nocomplain -type d [file join $root_dir modules *]]] {
    set rtl_files [concat $rtl_files [collect_glob [file join $d rtl] *.v]]
    set rtl_files [concat $rtl_files [collect_glob [file join $d rtl] *.vh]]
}
if {[llength $rtl_files] == 0} {
    puts "ERROR: no RTL found under top/ or common/ or modules/*/rtl/"
    exit 1
}
set has_top 0
foreach f $rtl_files {
    if {[file tail $f] eq "sys_top.v"} { set has_top 1 }
}
if {!$has_top} {
    puts "ERROR: top/sys_top.v 没被收进 RTL 列表，顶层会错，停止建工程"
    exit 1
}
puts "INFO: RTL files ([llength $rtl_files]):"
foreach f $rtl_files { puts "        $f" }
add_files -norecurse $rtl_files

# ---------------------------------------------------------------------------
# 可选 .mem 资源文件：modules/*/assets/**/*.mem
# ---------------------------------------------------------------------------
set mem_files {}
foreach d [lsort [glob -nocomplain -type d [file join $root_dir modules *]]] {
    set mem_files [concat $mem_files [collect_glob [file join $d assets] *.mem]]
    set mem_files [concat $mem_files [collect_glob [file join $d rtl] *.mem]]
}
if {[llength $mem_files] > 0} {
    add_files -norecurse $mem_files
    puts "INFO: MEM asset files ([llength $mem_files])"
}

# ---------------------------------------------------------------------------
# testbench：top/*_tb.v + modules/*/sim/*.v
# ---------------------------------------------------------------------------
set tb_files {}
foreach f [lsort [glob -nocomplain [file join $root_dir top *_tb.v]]] {
    lappend tb_files $f
}
foreach d [lsort [glob -nocomplain -type d [file join $root_dir modules *]]] {
    set tb_files [concat $tb_files [collect_glob [file join $d sim] *.v]]
}
if {[llength $tb_files] > 0} {
    add_files -fileset sim_1 -norecurse $tb_files
    puts "INFO: testbenches ([llength $tb_files])"
}

# ---------------------------------------------------------------------------
# 约束：xdc/*.xdc（自动收录 sys_pins.xdc + vga_cdc.xdc）
# ---------------------------------------------------------------------------
set xdc_files [lsort [glob -nocomplain [file join $root_dir xdc *.xdc]]]
if {[llength $xdc_files] == 0} {
    puts "ERROR: no .xdc found under xdc/"
    exit 1
}
puts "INFO: XDC files ([llength $xdc_files]):"
foreach f $xdc_files { puts "        [file tail $f]" }
add_files -fileset constrs_1 -norecurse $xdc_files

# ---------------------------------------------------------------------------
# 顶层设置
# ---------------------------------------------------------------------------
# DisplayOnly = GUI "Automatic Update, Manual Compile Order"
# 自动维护模块父子折叠层级树，同时人工/脚本锁定顶层 sys_top 不被误改
set_property source_mgmt_mode DisplayOnly [current_project]
set_property top sys_top [current_fileset]
update_compile_order -fileset sources_1

if {[llength $tb_files] > 0} {
    set_property top sys_tb [get_filesets sim_1]
    set_property xsim.simulate.runtime all [get_filesets sim_1]
    update_compile_order -fileset sim_1
}

puts "INFO: project created: $proj_dir/sys_proj.xpr"
puts "INFO: 打开工程：双击 work\\sys_proj\\sys_proj.xpr"
puts "PROJECT_CREATED"
