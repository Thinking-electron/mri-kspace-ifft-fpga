# Raw k-space → 2D IFFT → TFT-LCD: FPGA MRI 영상 복원 파이프라인

BRAM에 저장한 raw MRI k-space 데이터를 **순수 하드웨어 로직만으로** Xilinx FFT IP에 스트리밍하고, 2차원 IFFT로 복원한 영상을 FPGA 실습 보드의 7인치 TFT-LCD에 출력하는 프로젝트입니다. 프로세서(MicroBlaze 등)는 사용하지 않았습니다.

<p align="center">
  <img src="docs/images/lcd_result_board.jpg" width="48%" alt="보드 전체: TFT-LCD에 복원된 무릎 MRI 영상"/>
  <img src="docs/images/lcd_result_closeup.jpg" width="48%" alt="LCD 확대 사진"/>
</p>
<p align="center"><i>Spartan-7 보드의 TFT-LCD에 복원된 128×128 무릎 MRI 영상 (왼쪽: 보드 전체, 오른쪽: 확대)</i></p>

> 고려대학교 전자공학과 디지털시스템실험 기말 프로젝트 (2026년 2학기)

---

## 목차
- [배경](#배경)
- [시스템 구조](#시스템-구조)
- [하드웨어 / 개발 환경](#하드웨어--개발-환경)
- [저장소 구조](#저장소-구조)
- [빌드 및 실행](#빌드-및-실행)
- [구현 결과](#구현-결과)
- [검증](#검증)
- [데이터](#데이터)
- [팀](#팀)

---

## 배경

임상용 MRI(1.5T–3.0T)는 다중 위상 배열 코일 신호를 자석 가까이에서 바로 디지털로 변환합니다. 수신단(Digital Receiver Board)의 FPGA는 고속 ADC가 쏟아내는 raw 데이터를 DDC, decimation, 버퍼링을 거쳐 k-space 프레임으로 정렬하고, 백엔드는 완성된 프레임을 한 번에 처리합니다. 둘 사이의 속도와 처리 단위가 맞지 않기 때문에 **온칩 BRAM 기반 ping-pong(double buffering) 구조**가 핵심 완충 장치로 쓰입니다.

이 프로젝트는 그 데이터 흐름을 축소해서 재현합니다.

1. Python으로 raw k-space를 Q1.15 고정소수점 `.coe`로 변환해 BRAM에 적재합니다.
2. BRAM의 데이터를 AXI4-Stream으로 FFT IP에 스트리밍해 **행 방향 IFFT**를 수행합니다.
3. **Ping-pong BRAM으로 전치(transpose)** 한 뒤 **열 방향 IFFT**를 수행합니다. 첫 번째 열의 IFFT를 하려면 128번째 행까지의 결과가 모두 필요하기 때문입니다.
4. 복소수 결과의 크기(magnitude)를 구해 8-bit 픽셀로 만듭니다.
5. 800×480 TFT-LCD에 출력합니다.

## 시스템 구조

```mermaid
flowchart LR
    COE[(".coe<br/>k-space Q1.15")] -.초기화.-> BRAM
    subgraph CLK100["100 MHz 연산 도메인"]
        BRAM["blk_mem_gen_0<br/>k-space ROM"] --> RD["phase1_rom_reader"]
        RD -->|AXI4-Stream| ROW["phase2_ifft_row<br/>xfft_0 · 행 IFFT"]
        ROW --> PP["phase3_pingpong<br/>전치 버퍼"]
        PP -->|AXI4-Stream| COL["열 IFFT"]
        COL --> MAG["phase5_magnitude<br/>|X| → 8-bit"]
    end
    subgraph CLK33["33.3 MHz 픽셀 도메인"]
        DISP["phase6_display<br/>v_axi4s_vid_out_0 + v_tc_0"] --> LCD["7&quot; TFT-LCD<br/>800×480, 24-bit RGB"]
    end
    MAG --> DISP
    OSC["50 MHz 오실레이터"] --> MMCM["clk_wiz_0"]
    MMCM --> CLK100
    MMCM --> CLK33
```

<!-- TODO: 모듈 역할은 파일 이름 기준입니다. 실제 계층 구조(ifft2d_top 내부)에 맞는지 확인하고, 직접 그린 블록 다이어그램이 있으면 docs/images/block_diagram.png 로 추가 -->

| 모듈 | 파일 | 역할 |
|---|---|---|
| `mri_lcd_top` | `rtl/mri_lcd_top.v` | 최상위: 클록, 복원 파이프라인, 디스플레이 연결 |
| `ifft2d_top` | `rtl/ifft2d_top.v` | 2D IFFT 파이프라인 (phase 1–3) |
| `phase1_rom_reader` | `rtl/phase1_rom_reader.v` | BRAM 읽기 → AXI4-Stream 변환 |
| `phase2_ifft_row` | `rtl/phase2_ifft_row.v` | xfft_0를 사용한 행 IFFT |
| `phase3_pingpong` | `rtl/phase3_pingpong.v` | Ping-pong BRAM 전치 |
| `phase5_magnitude` | `rtl/phase5_magnitude.v` | 복소수 크기 계산, 8-bit 스케일링 |
| `phase6_display` | `rtl/phase6_display.v` | 128×128 영상을 LCD 타이밍에 맞춰 출력 |

**사용한 Xilinx IP:** `clk_wiz_0`, `blk_mem_gen_0`, `xfft_0`, `v_tc_0`, `v_axi4s_vid_out_0`

### 설계 포인트
<!-- TODO: 아래 항목을 실제 설계 내용으로 채우기 -->
- **Ping-pong 전치:** 
- **고정소수점 / IFFT 스케일링 스케줄:** 
- **클록 도메인 교차(CDC):** 
- **크기 계산 방식:** 

## 하드웨어 / 개발 환경

| 항목 | 내용 |
|---|---|
| FPGA | Xilinx Spartan-7 `xc7s75fgga484-1` (LUT 48,000 · FF 96,000 · DSP48E1 140 · 36Kb BRAM 90) |
| 보드 | 한백전자 FPGA Digital Logic Design 실습 보드 |
| 디스플레이 | 7인치 TFT-LCD, 800×480, 24-bit 병렬 RGB, 33.3 MHz |
| 클록 | 50 MHz 입력 → 100 MHz 연산 / 33.3 MHz 픽셀 |
| 툴 | Vivado 2022.2, Vivado Simulator (XSim) |
| 언어 | Verilog HDL, Python 3 (데이터 변환 및 골든 모델) |

## 저장소 구조

```
.
├── rtl/            Verilog 소스
├── sim/            테스트벤치
├── constraints/    XDC (핀 배치, 클록)
├── ip/             Xilinx IP 설정 (.xci만)
├── python/         .coe 생성, 골든 모델
├── data/           .coe 파일 위치 (원본 데이터는 커밋하지 않음)
├── scripts/        build.tcl, organize_repo.ps1
└── docs/           사진, 리포트
```

## 빌드 및 실행

**1. `.coe` 생성**
```bash
pip install -r python/requirements.txt
python python/make_coe.py <raw_kspace.h5> data/   # TODO: 실제 인자에 맞게 수정
```

**2. Vivado 프로젝트 생성과 비트스트림 빌드**
```bash
vivado -mode batch -source scripts/build.tcl
# 프로젝트만 만들려면: vivado -mode batch -source scripts/build.tcl -tclargs project_only
```
결과물은 `build/mri_lcd_top.bit`, 리포트는 `docs/reports/`에 생성됩니다.

**3. 보드 다운로드**  
Vivado Hardware Manager → Open Target → Program Device → `build/mri_lcd_top.bit`

미리 빌드한 비트스트림은 [Releases](../../releases)에서 받을 수 있습니다. <!-- TODO: Release 생성 후 확인 -->

## 구현 결과

Vivado 2022.2, Implementation 기본 전략 기준입니다.

**타이밍 (100 MHz 연산 클록)**

| WNS | TNS | WHS | THS | WBSS | TPWS | Failed Routes |
|---|---|---|---|---|---|---|
| +1.748 ns | 0.000 ns | +0.020 ns | 0.000 ns | +8.841 ns | 0.000 ns | 0 |

모든 타이밍 제약을 만족합니다.

**자원 사용량** <!-- TODO: docs/reports/utilization.txt 값으로 채우기 -->

| LUT | FF | BRAM (36Kb) | DSP48E1 |
|---|---|---|---|
|  / 48,000 |  / 96,000 |  / 90 |  / 140 |

**전력:** Total On-Chip Power 0.452 W

## 검증

- **기능 시뮬레이션:** XSim에서 AXI4-Stream 핸드셰이크, ping-pong 전치 순서, 클록 도메인 간 데이터 무결성 확인 <!-- TODO: 파형 캡처 추가 -->
- **골든 모델:** 하드웨어 출력 8-bit 픽셀과 `scipy.fft.ifft2` 결과를 비교

| 지표 | 값 |
|---|---|
| MSE |  <!-- TODO --> |

<!-- TODO: 소프트웨어 복원 영상과 하드웨어 출력 비교 이미지 → docs/images/golden_vs_fpga.png -->

## 데이터

raw k-space 데이터는 라이선스 문제로 이 저장소에 포함하지 않습니다. <!-- TODO: 데이터셋 이름과 받는 방법 -->  
`data/`에 `.coe` 파일을 두면 `build.tcl`이 자동으로 BRAM 초기화 파일로 지정합니다.

## 팀

| 이름 | 담당 |
|---|---|
| 양성모 |  <!-- TODO --> |
| 이서준 |  <!-- TODO --> |

## 라이선스

<!-- TODO: 팀원과 상의 후 결정 (예: MIT) -->
