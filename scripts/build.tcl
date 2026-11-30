# 사용법 (저장소 루트에서):
#   vivado -mode batch -source scripts/build.tcl            ; 프로젝트 생성 + 비트스트림
#   vivado -mode batch -source scripts/build.tcl -tclargs project_only   ; 프로젝트만 생성
set root  [file normalize [file join [file dirname [info script]] ..]]
set part  xc7s75fgga484-1
set build $root/build
set mode  [expr {[llength $argv] > 0 ? [lindex $argv 0] : "full"}]

create_project mri_ifft $build -part $part -force
set_property target_language   Verilog [current_project]
set_property simulator_language Mixed  [current_project]

# --- RTL / 제약 / 시뮬레이션 ---
add_files -norecurse [glob $root/rtl/*.v]
add_files -fileset constrs_1 -norecurse [glob $root/constraints/*.xdc]
add_files -fileset sim_1     -norecurse [glob $root/sim/*.v]

# --- IP (.xci를 build/ 안으로 복사해서 저장소를 깨끗하게 유지) ---
foreach xci [glob $root/ip/*/*.xci] { import_ip $xci }
upgrade_ip [get_ips] -quiet

# --- COE: xci 안의 D:/ 절대경로를 저장소 상대경로로 교체 ---
set coe [lindex [glob -nocomplain $root/data/*.coe] 0]
if {$coe eq ""} {
    puts "ERROR: no .coe file in data/. Generate it first with python/make_coe.py"
    exit 1
}
puts "INFO: COE = $coe"
set_property -dict [list CONFIG.Load_Init_File true CONFIG.Coe_File $coe] [get_ips blk_mem_gen_0]

set_property top mri_lcd_top [get_filesets sources_1]
update_compile_order -fileset sources_1
generate_target all [get_ips]

if {$mode eq "project_only"} { puts "INFO: project created at $build"; exit 0 }

launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { puts "ERROR: impl_1 failed"; exit 1 }

# README용 리포트
open_run impl_1
file mkdir $root/docs/reports
report_utilization    -file $root/docs/reports/utilization.txt
report_timing_summary -file $root/docs/reports/timing_summary.txt
report_power          -file $root/docs/reports/power.txt
file copy -force [glob $build/mri_ifft.runs/impl_1/*.bit] $root/build/mri_lcd_top.bit
puts "INFO: done -> build/mri_lcd_top.bit, docs/reports/"
