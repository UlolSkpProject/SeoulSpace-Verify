# Seoul Space Verify

SketchUp 2026용 공간 모델 검증 확장 프로그램입니다.

현재는 단일 실행 명령과 Modeling, RM 점검 기능을 포함합니다. Bounding Box는 준비 중 상태로 표시됩니다.

## Modeling / RM 점검

좌측에서 Modeling 또는 RM을 선택한 뒤 SketchUp에서 해당 Group 하나를 선택하고 같은 항목을 점검합니다.

1. `SolidGroup 확인`: 모든 말단 Group의 Solid 여부와 Group 계층 안의 Component, 치수, 텍스트 및 비정상 위치의 raw geometry 확인
2. `재질 검사`: FrontFace Material 누락과 Group, Edge Material을 확인합니다. Modeling은 불투명 FrontFace의 불필요한 BackFace Material을, RM은 BackFace Material 누락을 확인합니다.
3. `뒤집힌 Face 검사`: 말단 Solid Group의 Face 방향 확인
4. `Solid 겹침 검사`: 말단 Solid Group 사이의 체적 Overlap 확인

모델링 계층 노드는 Group만 허용하며, Face와 Edge는 말단 Group 내부에서만 허용합니다.

Target Group 카드 아래의 접이식 `점검 항목 선택` 영역에서 실행할 규칙을 선택할 수 있습니다. Modeling과 RM 모두 SolidGroup 확인과 재질 검사는 기본 선택되며 시간이 오래 걸릴 수 있는 뒤집힌 Face 검사와 Solid 겹침 검사는 기본 해제됩니다. 하나 이상의 항목을 선택해야 점검을 실행할 수 있으며, 선택하지 않은 규칙은 검사 단계, Progress, 결과 Card에서 제외됩니다.

점검은 항목별 비동기 단계로 실행되어 완료된 검사 Card부터 표시합니다. 뒤집힌 Face 검사는 먼저 말단 Solid Group 수를 계산하고 Solid 하나의 검사가 끝날 때마다 진행률을 갱신합니다. Solid 겹침 검사는 Bounding Box가 겹치는 후보 쌍만 임시 Boolean 교차 검사하며, 후보 쌍 하나가 끝날 때마다 진행률을 갱신합니다. 원본 Solid는 변경하지 않습니다.

Modeling 검사에서는 FrontFace 재질의 `alpha`가 `1.0` 미만이거나 32bpp Texture에 `255` 미만의 Alpha 픽셀이 있으면 투명 재질로 판단하며, 이 경우 BackFace Material을 허용합니다. RM 검사는 투명 여부와 관계없이 각 Face의 BackFace Material 누락을 확인합니다.

Material 결과는 FrontFace, Group, Edge, BackFace 항목으로 구분합니다. Edge Material은 개별 상세 목록 대신 일괄 제거 버튼을 제공하며, 제거 작업은 SketchUp Undo로 되돌릴 수 있습니다.

- SolidGroup 확인의 허용되지 않는 객체, 뒤집힌 Face 검사, FrontFace Material 누락, BackFace Material, Raw Geometry 오류를 클릭하면 해당 Group 편집 경로로 들어갑니다.
- Solid 겹침 오류를 클릭하면 해당 두 Solid만 표시하고, Boolean 교차 결과를 붉은 반투명 3D Overlay와 경계선으로 표시합니다. 선택된 카드를 다시 클릭하거나 다른 UI 영역을 클릭하거나 점검 Dialog를 닫으면 Overlay가 제거됩니다.
- Modeling의 불필요한 BackFace Material은 항목별 제거와 일괄 제거를 지원합니다.
- Group Material은 항목별 상속과 일괄 상속을 지원합니다. 상속 전 확인 모달을 표시합니다.
- Group Material 상속은 재질 없는 하위 Group을 통과해 재질 없는 Face까지 이어지며, 별도 재질이 있는 하위 Group부터는 해당 재질을 사용합니다. 투명 재질은 FrontFace와 BackFace 양쪽에, 불투명 재질은 FrontFace에만 적용합니다. 상속 후 Group Material은 기본 재질로 변경됩니다.
- FrontFace Material 누락은 Face 자체와 모든 상위 Group에 상속 가능한 재질이 없을 때만 오류로 판정합니다.

Raw Geometry 오류를 클릭하면 해당 Group을 편집 경로로 엽니다. 다른 UI 영역을 클릭하거나 점검 창을 닫으면 기존 편집 경로와 선택 상태를 복원합니다.

## 구조

```text
SeoulSpaceVerify/
├── seoul_space_verify.rb
└── seoul_space_verify/
    ├── core.rb
    ├── application.rb
    ├── face_orientation_inspector.rb
    ├── modeling_inspector.rb
    ├── modeling_material_service.rb
    ├── solid_overlap_inspector.rb
    ├── overlap_overlay.rb
    ├── model_focus_service.rb
    ├── material_transparency_cache.rb
    ├── icons/
    │   └── verify.svg
    └── ui/
        ├── main_dialog.rb
        ├── main/
        │   ├── index.html
        │   ├── style.css
        │   └── app.js
        └── shared/
            └── dialog_guard.js
```

- `seoul_space_verify.rb`: SketchUp 확장 등록용 로더
- `seoul_space_verify/core.rb`: 단일 메뉴와 툴바 명령 등록
- `seoul_space_verify/application.rb`: SketchUp 선택 항목과 점검 실행 연결
- `seoul_space_verify/face_orientation_inspector.rb`: 폐곡면 연결 관계와 signed volume을 이용한 Reversed Face 판정
- `seoul_space_verify/modeling_inspector.rb`: Modeling 점검 규칙
- `seoul_space_verify/modeling_material_service.rb`: Modeling Group의 Edge Material 정리
- `seoul_space_verify/solid_overlap_inspector.rb`: 말단 Solid의 Bounding Box 후보 선별 및 임시 Boolean 교차 검사
- `seoul_space_verify/overlap_overlay.rb`: 선택한 Solid 겹침 체적의 비파괴 3D Overlay 표시
- `seoul_space_verify/model_focus_service.rb`: Raw Geometry Group Focus 및 모델 표시 상태 복원
- `seoul_space_verify/material_transparency_cache.rb`: 재질 및 Texture Alpha 판정 캐시
- `seoul_space_verify/ui/main_dialog.rb`: 하나만 유지되는 메인 점검 창
- `seoul_space_verify/ui/shared/dialog_guard.js`: 드래그, 외부 파일 드롭, 우클릭 방지
