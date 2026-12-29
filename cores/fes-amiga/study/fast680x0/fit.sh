#!/bin/bash
# Compile-only fit of the trial pipeline: fit.sh OUTPUT PERIOD_NS SEED [name=value parameters]. Runs under a Quartus lease; QUARTUS_ROOTDIR is set.
set -eu
here=$(cd "$(dirname "$0")" && pwd); out=$1 period=$2 seed=$3; shift 3
q=$QUARTUS_ROOTDIR/bin; [ -x "$q/quartus_syn" ] || q=$QUARTUS_ROOTDIR/quartus/bin
mkdir -p "$out"; cp "$here"/trial_*.sv "$out"; cd "$out"
cat > trial.sdc <<S
create_clock -name clk -period $period [get_ports clk]
derive_clock_uncertainty
set_false_path -from [remove_from_collection [all_inputs] [get_ports clk]]
set_false_path -to [all_outputs]
S
echo 'PROJECT_REVISION = "trial"' > trial.qpf
{ cat <<S
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY trial_core
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name NUM_PARALLEL_PROCESSORS 8
set_global_assignment -name SEED $seed
set_global_assignment -name SDC_FILE trial.sdc
set_global_assignment -name OPTIMIZATION_MODE "HIGH PERFORMANCE EFFORT"
set_instance_assignment -name IO_STANDARD "1.1-V" -to clk
S
for f in trial_pkg trial_ram trial_front trial_decode trial_exec trial_core; do echo "set_global_assignment -name SYSTEMVERILOG_FILE $f.sv"; done
for p in "$@"; do echo "set_parameter -name ${p%=*} ${p#*=}"; done
for p in rst i_req 'i_addr[*]' i_ack i_valid 'i_data[*]' d_req d_we 'd_addr[*]' 'd_wdata[*]' d_ack d_valid 'd_data[*]' io_we 'io_addr[*]' 'io_data[*]' retired halted 'events[*]'; do
  echo "set_instance_assignment -name VIRTUAL_PIN ON -to {$p}"; done; } > trial.qsf
cat > paths.tcl <<'S'
project_open trial
create_timing_netlist
read_sdc
update_timing_netlist
set low 1000; set lowname ""
foreach_in_collection c [get_available_operating_conditions] {
    set_operating_conditions $c
    update_timing_netlist
    set name [get_operating_conditions_info -display_name $c]
    foreach r [get_clock_fmax_info] {puts "FMAX $name: $r"}
    foreach_in_collection p [get_timing_paths -setup -npaths 1] {
        set slack [get_path_info -slack $p]; puts "SETUP $slack"
        if {$slack < $low} {set low $slack; set lowname $name}
    }
    foreach_in_collection p [get_timing_paths -hold -npaths 1] {puts "HOLD [get_path_info -slack $p]"}
}
foreach_in_collection c [get_available_operating_conditions] {
    if {[get_operating_conditions_info -display_name $c] eq $lowname} {
        set_operating_conditions $c
        update_timing_netlist
        foreach_in_collection p [get_timing_paths -setup -npaths 1500 -nworst 1] {
            puts "PATH [format %.3f [get_path_info -slack $p]] [get_node_info -name [get_path_info -from $p]] -> [get_node_info -name [get_path_info -to $p]] levels [get_path_info -num_logic_levels $p]"
        }
    }
}
S
for step in "quartus_syn trial" "quartus_fit trial" "quartus_sta trial" "quartus_sta -t paths.tcl"; do
  echo "== $step $(date +%T)"; "$q"/$step > "log.${step// /_}" 2>&1 || { grep -E "Error" "log.${step// /_}" | head -30; exit 1; }
done
grep -E "^(FMAX|SETUP|HOLD)" "log.quartus_sta_-t_paths.tcl" || tail -20 "log.quartus_sta_-t_paths.tcl"
grep -hE "ALMs needed|Total dedicated logic registers|M20K blocks|DSP Blocks Needed|MLAB" output_files/trial.fit.rpt | sort -u | head -20
# The worst path between each pair of registers, bit numbers left out.
grep ^PATH "log.quartus_sta_-t_paths.tcl" | sed -E 's/\[[0-9]+\]//g; s/_BLOCK_INPUT[A-Za-z0-9_]*//g; s/~[A-Za-z0-9_]+//g' | awk '{k=$3" "$5; if(!(k in s)||$2<s[k]){s[k]=$2;l[k]=$7} n[k]++} END{for(k in s) print "GROUP",s[k],k,"levels",l[k],"count",n[k]}' | sort -k2 -n | head -45
