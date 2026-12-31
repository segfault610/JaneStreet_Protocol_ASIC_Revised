# Constrain HPS reference clock (100 MHz) and let derive_pll_clocks constrain the 60 MHz PLL output.
create_clock -name h2f_user0_clk -period 10.000 [get_nets *h2f_user0_clock*]
derive_pll_clocks
derive_clock_uncertainty
