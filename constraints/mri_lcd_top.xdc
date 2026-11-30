## ============================================================================
## mri_lcd_top.xdc  -  pin constraints
##   LCD pins : from the textbook pin table (TFTLCD_*), filled in.
##   Clock / reset button / LEDs : still XX -> fill in from the board manual.
##   Touch_* pins (L22, L20, L19, L21, M18, N18) are not used by this design.
##   The board has no backlight pin, so lcd_bl_en was removed from mri_lcd_top.v.
## ============================================================================

## ---------------- 50 MHz oscillator (FILL IN the pin) ----------------
##   clk_wiz_0 : Input Frequency = 50 MHz, outputs 100 MHz and 33.333 MHz
set_property -dict { PACKAGE_PIN U18  IOSTANDARD LVCMOS33 } [get_ports clk_50m]

## ---------------- reset button (FILL IN) ----------------
set_property -dict { PACKAGE_PIN Y6  IOSTANDARD LVCMOS33 } [get_ports btn_rst]
set_false_path -from [get_ports btn_rst]

## ---------------- LCD control ----------------
set_property -dict { PACKAGE_PIN J22  IOSTANDARD LVCMOS33 } [get_ports lcd_dclk]
set_property -dict { PACKAGE_PIN L18  IOSTANDARD LVCMOS33 } [get_ports lcd_de]
set_property -dict { PACKAGE_PIN K19  IOSTANDARD LVCMOS33 } [get_ports lcd_hsync]
set_property -dict { PACKAGE_PIN K22  IOSTANDARD LVCMOS33 } [get_ports lcd_vsync]
set_property -dict { PACKAGE_PIN K18  IOSTANDARD LVCMOS33 } [get_ports lcd_disp]

## ---------------- LCD data (R) ----------------
set_property -dict { PACKAGE_PIN B20  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[0]}]
set_property -dict { PACKAGE_PIN B21  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[1]}]
set_property -dict { PACKAGE_PIN B22  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[2]}]
set_property -dict { PACKAGE_PIN C20  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[3]}]
set_property -dict { PACKAGE_PIN C22  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[4]}]
set_property -dict { PACKAGE_PIN D20  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[5]}]
set_property -dict { PACKAGE_PIN D21  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[6]}]
set_property -dict { PACKAGE_PIN D22  IOSTANDARD LVCMOS33 } [get_ports {lcd_r[7]}]

## ---------------- LCD data (G) ----------------
set_property -dict { PACKAGE_PIN E22  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[0]}]
set_property -dict { PACKAGE_PIN F18  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[1]}]
set_property -dict { PACKAGE_PIN F19  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[2]}]
set_property -dict { PACKAGE_PIN F20  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[3]}]
set_property -dict { PACKAGE_PIN F21  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[4]}]
set_property -dict { PACKAGE_PIN F22  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[5]}]
set_property -dict { PACKAGE_PIN G20  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[6]}]
set_property -dict { PACKAGE_PIN G21  IOSTANDARD LVCMOS33 } [get_ports {lcd_g[7]}]

## ---------------- LCD data (B) ----------------
set_property -dict { PACKAGE_PIN G22  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[0]}]
set_property -dict { PACKAGE_PIN H18  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[1]}]
set_property -dict { PACKAGE_PIN H19  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[2]}]
set_property -dict { PACKAGE_PIN H20  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[3]}]
set_property -dict { PACKAGE_PIN H21  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[4]}]
set_property -dict { PACKAGE_PIN J19  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[5]}]
set_property -dict { PACKAGE_PIN J20  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[6]}]
set_property -dict { PACKAGE_PIN J21  IOSTANDARD LVCMOS33 } [get_ports {lcd_b[7]}]

## ---------------- LEDs (FILL IN) ----------------
set_property -dict { PACKAGE_PIN U5  IOSTANDARD LVCMOS33 } [get_ports {led[0]}]
set_property -dict { PACKAGE_PIN V1  IOSTANDARD LVCMOS33 } [get_ports {led[1]}]
set_property -dict { PACKAGE_PIN V4  IOSTANDARD LVCMOS33 } [get_ports {led[2]}]
set_property -dict { PACKAGE_PIN V5  IOSTANDARD LVCMOS33 } [get_ports {led[3]}]

## ---------------- configuration ----------------
set_property CFGBVS VCCO        [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets u_clk/inst/clk_in1_clk_wiz_0]