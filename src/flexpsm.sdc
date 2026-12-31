# Timing constraints for FlexPSM on IHP SG13CMOS5L (60 MHz).
# Hold checks compare the same clock edge with itself, so 0.10 ns uncertainty
# avoids excessive hold-fix delay buffer insertion.
source $::env(SCRIPTS_DIR)/base.sdc
set_clock_uncertainty -hold 0.10 [get_clocks clk]
