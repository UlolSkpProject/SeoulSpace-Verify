# SeoulSpace Verify · SketchUp 2026 수락 스모크 체크리스트

> 범위: 기술 평가 V-R06 — SketchUp 2026 실환경 실행 증거 확보. 이 문서는 **테스트 계획**이며, 테스트 수행 또는 통과를 의미하지 않습니다. 검사 구현, 빌드, 배포 절차를 변경하지 않습니다.

## 실행 원칙

- **대상 환경:** SketchUp 2026 데스크톱, 검증 대상 extension commit과 실제 로드된 Native `.so` 조합. 정확한 SketchUp 빌드/OS/확장 버전/Native 파일 해시는 [결과 양식](smoke_result_template.md)에 기록합니다.
- **모델:** 아래 S01–S09는 *모델 구성 요구사항*입니다. 같은 이름의 `.skp` 파일이 저장소에 존재한다고 가정하지 않습니다. 직접 준비한 고정 `.skp` 파일을 복제하여 사용하고, 각 원본 파일의 SHA-256 및 보관 위치를 기록합니다.
- **원본 보존:** 모든 모델 변경 시험은 **작업 복사본**에서 수행합니다. 사전·사후 World-space Bounding Box/대표 정점/Group·Definition·Face 수/태그·재질을 조건에 맞게 비교하고, 필요 시 Undo 후 원본과 비교합니다.
- **기록:** 각 스모크 실행은 결과 양식 사본을 `docs/smoke-results/<extension-version>-sketchup-2026-<YYYY-MM-DD>.md`로 저장해 Commit합니다. 같은 버전 재실행은 파일명을 구별하거나 기존 파일에 명시적으로 별도 실행 구간을 추가합니다. **미실행·증거 없음은 통과로 표시하지 않습니다.**
- **상태:** `PASS`(기대결과+증거 확인), `FAIL`(기대결과와 불일치), `BLOCKED`(환경/모델 부재 등으로 검사 불가), `NOT_RUN`(미실행). `PASS`에 실행자·시각·증거 경로가 빠지면 미검증으로 취급합니다.
- **중단 기준:** 모델 외형/좌표 예상 밖 변경, Undo 실패, 취소 후 작업 지속, SketchUp crash, 모델 파일 손상, Native 오류 발생 시 해당 사례는 `FAIL`로 기록하고 재현 모델·로그를 남깁니다. 다음 위험한 조작은 진행하지 않습니다.

## 고정 스모크 모델 9종

| ID | 모델 구성/고정 조건 | 실행 절차 | 최소 수락 조건 |
|---|---|---|---|
| S01 · 일반 Modeling | 고유 Definition의 Solid Group·Solid Component 포함, Scale/Shear 정규화 불필요 | Modeling 검사 실행, 결과 Card 확인 | 구조변경 승인창 없이 시작. 준비 단계에 의한 모델 변경 없음. 검사 완료/결과 연결 정상 |
| S02 · Shared Definition | 둘 이상의 Group이 같은 Definition 공유; 최소 한 Group에 검사 준비상 고유화가 필요한 구조 | 검사 실행 → 변경 후보 확인 → **취소** → 재실행 → **승인** | 취소 시 모델과 기존 결과·세션 상태 보존. 승인 시 해당 대상만 준비, 타 Instance 의도치 않은 변경 없음. Undo 가능 |
| S03 · Scale/Shear/Reflection | 비균등 Scale, Shear, 미러(음수 determinant) Solid Group 각 1개 이상. 대표 World-space 정점·AABB 사전 기록 | Modeling 검사 → 승인 → 전후 변환/Geometry 비교 → Undo | 후보·경고 표시. 사전/사후 World-space 형상과 위치가 허용오차 내 동일. Undo가 준비 변경을 되돌림 |
| S04 · RM↔Modeling 겹침 | 별도 최상위 RM/Modeling Group, 구조와 접촉/겹침 RM 사례 및 분류 태그 | RM의 `Modeling과 겹침 검사` 선택, 두 Group 지정 후 실행 | 양쪽 지정 필수. 후보 산출/검사 결과가 사전 정답표와 일치. 오류/경고/정상 제외 분류 일치 |
| S05 · Solid Overlap 경계 | 분리, 면접촉, 확정적 체적 중첩, 임계값 근처 얇은 중첩의 Solid 쌍 포함 | Modeling 또는 RM `Solid 겹침 검사` 전체/표시된 Solid만 각각 검사 | 분리·단순 접촉은 부당한 겹침 오류 없음. Direct/Thin/2차 검증 분기가 검사 정책과 일치. 숨김/Tag off 대상 처리 일치 |
| S06 · Door 접촉 | Door가 RM과 0/1/2/3개 이상 접촉하는 사례, 근접 보정 가능·불가 사례 | RM Door 검사 및 해당 오류의 자동 수정/결과 선택 | 접촉 개수에 따른 판정 및 자동수정 대상 정확. 실패 시 잘못된 Face/인접 Geometry 수정 없음. 수정은 Undo 가능 |
| S07 · Bounding Box | 유효 AABB와 잘못된 재질·태그·중심·Bounds 사례, Modeling Group 유·무 두 상황 | BB 검사 및 Bounds 일치 선택 조건 확인; 별도 복사본에서 자동 수정 | Bounding Box에서 V-R01 Modeling/RM 전처리 새로 실행하지 않음. 개별 검사·수정 및 Undo 정상. Modeling 미지정 시 의존 규칙 비활성 |
| S08 · 미사용 항목 | 미사용 Material/Tag/Style/Environment/Orphan Definition과 실제 사용 중인 항목 혼재 | 미사용 항목 검사, 지정 후보만 Purge, 재검사/Undo | 특정 Group 없이 검사 가능. 사용 중인 항목 삭제 없음. 선택한 미사용 후보만 제거. Undo 가능. 전처리 승인창 없음 |
| S09 · 다중 검사/취소/포커스 | Modeling·RM·BB 각 결과를 낼 수 있는 모델, Solid Overlap Overlay 확인 가능 | 다중 카드 연속 실행 → 일부 진행 중 취소 → 이전 결과/Overlay/Camera/선택 복귀 확인. 변경 대상에서는 승인창 취소도 확인 | 시작 전 승인 취소는 기존 검사 결과를 지우지 않음. 진행 중 취소 시 완료분과 취소 상태 분리. Overlay와 Camera/선택/편집 경로가 기존 규칙대로 복원 |

### 시험 준비 시 필요한 기준 데이터

- **S03:** 대표 정점의 월드 좌표와 AABB를 준비 전·후 같은 좌표계에서 기록. 비교 허용오차는 테스트 모델의 허용오차를 명시하며 임의로 넓히지 않습니다.
- **S04–S06:** 기대 결과를 테스트 전에 작성한 *정답표* (대상 Entity PID/경로, 규칙, 기대 Error/Warning/정상/제외, 근거), 결과와 직접 대조합니다.
- **S02, S03, S07, S08:** Undo 전후의 Entity/Definition/Material/Tag 개수 및 대표 원본 데이터를 보관합니다.
- **S09:** 선택·표시/숨김·카메라 상태와 기존 결과의 전후 스크린샷 또는 로그를 확보합니다.
- **범위 확인:** 검사 유형(누적 Modeling→RM→BB→미사용), 공간 구분(해당 시), 전체/표시된 Solid 범위, 실행 선택 규칙을 기록합니다.

## 실행 증거와 버전별 보존

1. `docs/smoke_result_template.md`를 복사하여 위 파일명으로 새 결과 파일을 만듭니다. **템플릿 자체에 실행 결과를 기록하지 않습니다.**
2. SketchUp의 전체 버전 및 OS, Extension 릴리스/Commit SHA, Native `.so` SHA-256, 각 입력 `.skp` 해시, 사용한 카탈로그 파일 버전/해시(해당 시)를 기입합니다.
3. S01–S09별 상태, 시작/종료 시각, 측정된 결과, 스크린샷·Ruby Console·로그·정답표의 접근 가능한 보관 위치를 기록합니다. 개인식별정보나 비공개 모델 내용은 저장소에 직접 첨부하지 않습니다.
4. 결함 발견 시 관찰값·기대값·재현 절차·이슈 URL/번호를 기록합니다. 증거가 없거나 SKP 모델이 미제공되면 `NOT_RUN` 또는 `BLOCKED`를 유지합니다.
5. 필수 사례 9개가 모두 증거 있는 `PASS`이고 미해결 중단 조건이 없는 경우에만 전체 결과를 `PASS`로 표시합니다. 그렇지 않으면 `FAIL`/`BLOCKED`/`NOT_RUN` 중 실제 상태를 표시합니다.

## CI/자동화와의 경계

현재 배포 워크플로가 SketchUp 2026 GUI + Native `.so`를 실행해 위 9개 모델을 검증한다고 가정하지 않습니다. Ruby 단위 테스트나 Native 단위 테스트의 성공도 **SketchUp 2026 통합 수락 PASS를 대체하지 않습니다.** GUI 스모크 결과는 버전별로 별도 보존합니다.
