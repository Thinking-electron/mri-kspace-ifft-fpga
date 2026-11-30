# 기존 Vivado 작업 폴더에서 깃허브용 저장소 폴더로 필요한 파일만 복사합니다.
# 원본은 건드리지 않습니다.  사용법:  powershell -ExecutionPolicy Bypass -File organize_repo.ps1
$src  = "D:\MRIproject"                  # .v / .xdc / .coe 가 있는 곳 (xpr 기준 $PPRDIR/..)
$proj = "$src\coe2BRAM2"                 # Vivado 프로젝트 폴더
$dst  = "D:\mri-kspace-ifft-fpga"        # 새 저장소 (원하는 경로로 수정)

$dirs = "rtl","sim","constraints","ip","data","python","docs\images","scripts"
$dirs | ForEach-Object { New-Item -ItemType Directory -Force -Path "$dst\$_" | Out-Null }

# --- RTL: 실제 합성에 쓰이는 파일만 (비활성 phase6_display.v, phase6_display_3.v 제외) ---
$rtl = @{
  "mri_lcd_top.v"         = "mri_lcd_top.v"
  "ifft2d_top.v"          = "ifft2d_top.v"
  "phase1_rom_reader.v"   = "phase1_rom_reader.v"
  "phase2_ifft_row.v"     = "phase2_ifft_row.v"
  "phase3_pingpong.v"     = "phase3_pingpong.v"
  "phase5_magnitude.v"    = "phase5_magnitude.v"
  "phase6_display_1124.v" = "phase6_display.v"     # 날짜 접미사 제거 (모듈명은 그대로)
}
foreach ($k in $rtl.Keys) { Copy-Item "$src\$k" "$dst\rtl\$($rtl[$k])" }

# --- 시뮬레이션 (비활성 tb_phase6.v, tb_coe2BRAM2.v 제외) ---
"tb_phase6_2.v","tb_ifft2d_top.v","tb_phase12_top.v","tb_phase5.v" |
  ForEach-Object { Copy-Item "$src\$_" "$dst\sim\$_" }

# --- 제약 ---
Copy-Item "$src\mri_lcd_top.xdc" "$dst\constraints\mri_lcd_top.xdc"

# --- IP: .xci만 ---
"blk_mem_gen_0","xfft_0","v_tc_0","v_axi4s_vid_out_0","clk_wiz_0" | ForEach-Object {
  New-Item -ItemType Directory -Force -Path "$dst\ip\$_" | Out-Null
  Copy-Item "$proj\coe2BRAM2.srcs\sources_1\ip\$_\$_.xci" "$dst\ip\$_\"
}

# --- COE: 로컬 빌드용 (.gitignore로 커밋 제외됨) ---
Copy-Item "$src\mri_kspace_128x128fixed.coe" "$dst\data\"

Write-Host "완료: $dst"
Write-Host "남은 일: python/ 에 COE 생성 스크립트와 골든 모델 넣기, docs/images 에 LCD 사진 넣기"
