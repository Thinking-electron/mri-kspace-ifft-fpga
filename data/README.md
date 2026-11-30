# data/

이 폴더에 BRAM 초기화 파일(`.coe`)을 둡니다. `scripts/build.tcl`은 여기 있는 첫 번째 `.coe`를 `blk_mem_gen_0`에 연결합니다.

- 원본 raw k-space(`.h5`)와 거기서 만든 `.coe`는 데이터 라이선스 때문에 커밋하지 않습니다(`.gitignore` 처리).
- 형식: 128×128 복소수, Signed Q1.15 (실수/허수 각 16-bit)  <!-- TODO: 비트 배치(상위=허수? 실수?) 확인 -->
- 데이터 출처: <!-- TODO -->
- 생성 방법: `python ../python/make_coe.py ...`  <!-- TODO -->
