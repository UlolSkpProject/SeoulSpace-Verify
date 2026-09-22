# Seoul Space Verify

SketchUp 2026용 공간 모델 검증 확장 프로그램입니다.

현재는 단일 실행 명령과 Modeling, RM, BoundingBox 점검 기능을 포함합니다.

## Modeling / RM 점검

창 헤더에는 현재 모델 파일명이 표시됩니다. 그 아래에서 SketchUp Group을 하나씩 선택해 Modeling, RM, BoundingBox 역할에 각각 지정합니다. 지정된 역할의 검사 체크박스가 활성화되며, 체크한 검사는 Modeling → RM → BoundingBox 순서로 실행됩니다. 세 검사 카드는 가로로 배치되고, 완료된 결과가 있는 카드만 하단의 `결과 보기` 버튼으로 모달을 열 수 있습니다. `점검 실행`은 검사 카드 영역 안에 있으며, 실행 중에는 진행 상황을 모달에 표시합니다.

1. `SolidGroup 확인`: 모든 말단 Group의 Solid 여부와 Group 계층 안의 Component, 치수, 텍스트 및 비정상 위치의 raw geometry 확인
2. `재질 검사`: FrontFace Material 누락과 Group, Edge Material을 확인합니다. Modeling은 불투명 FrontFace의 불필요한 BackFace Material을, RM은 BackFace Material 누락을 확인합니다.
3. `뒤집힌 Face 검사`: 말단 Solid Group의 Face 방향 확인
4. `Solid 겹침 검사`: 말단 Solid Group 사이의 체적 Overlap 확인

모델링 계층 노드는 Group만 허용하며, Face와 Edge는 말단 Group 내부에서만 허용합니다.

Group 선택 아래의 `점검 항목 선택` 카드에서 Modeling, RM, BB의 규칙을 각각 선택할 수 있습니다. Modeling과 RM은 SolidGroup 확인과 재질 검사가 기본 선택되고, 뒤집힌 Face 검사와 Solid 겹침 검사는 기본 해제됩니다. 검사할 카드마다 하나 이상의 항목을 선택해야 `점검 실행`을 누를 수 있으며, 선택하지 않은 규칙은 검사 단계, Progress, 결과 Card에서 제외됩니다.

Solid 겹침 검사 카드의 범위 선택은 기본값인 `전체`와 `표시된 Solid만`을 제공합니다. `표시된 Solid만`은 숨긴 Group, 숨긴 상위 Group, 꺼진 Tag 또는 Tag Folder에 속한 말단 Solid를 후보에서 제외합니다.

점검은 항목별 비동기 단계로 실행되어 완료된 검사 Card부터 표시합니다. 뒤집힌 Face 검사는 먼저 말단 Solid Group 수를 계산하고 Solid 하나의 검사가 끝날 때마다 진행률을 갱신합니다. Solid 겹침 검사는 Group Bounding Box가 겹치는 후보를 찾은 뒤 각 Group을 연결된 Shell로 분리하고, Shell Bounding Box가 겹치는 조합만 임시 Boolean 교차 검사합니다. 후보 Group 쌍 하나가 끝날 때마다 진행률을 갱신하며 원본 Solid는 변경하지 않습니다.

Modeling 검사에서는 FrontFace 재질의 `alpha`가 `1.0` 미만이거나 32bpp Texture에 `255` 미만의 Alpha 픽셀이 있으면 투명 재질로 판단하며, 이 경우 BackFace Material을 허용합니다. RM 검사는 투명 여부와 관계없이 각 Face의 BackFace Material 누락을 확인합니다.

Material 결과는 FrontFace, Group, Edge, BackFace 항목으로 구분합니다. Edge Material은 개별 상세 목록 대신 일괄 제거 버튼을 제공하며, 제거 작업은 SketchUp Undo로 되돌릴 수 있습니다.

- SolidGroup 확인의 허용되지 않는 객체, 뒤집힌 Face 검사, FrontFace Material 누락, BackFace Material, Raw Geometry 오류를 클릭하면 해당 Group 편집 경로로 들어갑니다.
- Solid 겹침 오류를 클릭하면 해당 두 Solid만 표시하고, Boolean 교차 결과를 붉은 반투명 3D Overlay와 경계선으로 표시합니다. 선택된 카드를 다시 클릭하거나 다른 UI 영역을 클릭하거나 점검 Dialog를 닫으면 Overlay가 제거됩니다.
- Modeling의 불필요한 BackFace Material은 항목별 제거와 일괄 제거를 지원합니다.
- Group Material은 항목별 상속과 일괄 상속을 지원합니다. 상속 전 확인 모달을 표시합니다.
- Group Material 상속은 재질 없는 하위 Group을 통과해 재질 없는 Face까지 이어지며, 별도 재질이 있는 하위 Group부터는 해당 재질을 사용합니다. 투명 재질은 FrontFace와 BackFace 양쪽에, 불투명 재질은 FrontFace에만 적용합니다. 상속 후 Group Material은 기본 재질로 변경됩니다.
- FrontFace Material 누락은 Face 자체와 모든 상위 Group에 상속 가능한 재질이 없을 때만 오류로 판정합니다.

Raw Geometry 오류를 클릭하면 해당 Group을 편집 경로로 엽니다. 다른 UI 영역을 클릭하거나 점검 창을 닫으면 기존 편집 경로와 선택 상태를 복원합니다.

## BoundingBox 점검

상단 Group 선택 영역에서 BoundingBox와 Modeling 그룹을 각각 지정합니다. SketchUp 선택을 바꿔도 지정한 Group은 유지되며, BoundingBox 검사는 두 Group이 모두 지정되어야 실행할 수 있습니다.

1. `SolidGroup · AABB 확인`: BoundingBox가 SolidGroup이고 X, Y, Z축에 정렬된 직육면체인지 확인
2. `중심 좌표 확인`: BoundingBox 중심의 X, Y 좌표가 0, 0인지 확인
3. `내부 재질 확인`: Face 앞·뒷면과 Edge에 재질이 없는지 확인하고, 오류 시 일괄 제거 지원
4. `Modeling Bounds 일치`: 하위 Group의 변환을 누적해 실제 Face/Edge 정점을 월드 좌표로 변환하고, 그 정점에서 계산한 Modeling AABB가 BoundingBox와 일치하는지 확인
5. `BoundingBox 태그`: BoundingBox Group에 이름이 정확히 `boundingbox`인 태그가 지정됐는지 확인. 없거나 다른 태그면 실패하며, 결과의 `태그 생성·부여` 버튼으로 기존 태그를 재사용하거나 새로 생성해 Group에 지정

좌표와 Bounds 비교에는 0.01 mm 허용오차를 적용합니다. 재질 제거와 태그 지정 작업은 SketchUp Undo로 되돌릴 수 있습니다.

BoundingBox 중심 X/Y가 (0, 0)이 아니면 결과 카드에 `0,0으로 이동` 버튼이 표시됩니다. Modeling, RM, BoundingBox Group을 모두 지정한 경우에만 버튼이 활성화되며, BoundingBox 중심을 원점으로 보내는 동일한 월드 X/Y 이동을 세 Group에 적용합니다. Z 좌표와 Group 간 상대 위치는 유지하고, 이동 작업은 SketchUp Undo로 되돌릴 수 있습니다.

## 구조

```text
SeoulSpaceVerify/
├── seoul_space_verify.rb
└── seoul_space_verify/
    ├── core.rb
    ├── application.rb
    ├── bounding_box_inspector.rb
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
- `seoul_space_verify/bounding_box_inspector.rb`: BoundingBox 형상, 중심, 재질 및 Modeling Bounds 점검
- `seoul_space_verify/face_orientation_inspector.rb`: 폐곡면 연결 관계와 signed volume을 이용한 Reversed Face 판정
- `seoul_space_verify/modeling_inspector.rb`: Modeling 점검 규칙
- `seoul_space_verify/modeling_material_service.rb`: Modeling Group의 Edge Material 정리
- `seoul_space_verify/solid_overlap_inspector.rb`: 말단 Solid의 Bounding Box 후보 선별 및 임시 Boolean 교차 검사
- `seoul_space_verify/overlap_overlay.rb`: 선택한 Solid 겹침 체적의 비파괴 3D Overlay 표시
- `seoul_space_verify/model_focus_service.rb`: Raw Geometry Group Focus 및 모델 표시 상태 복원
- `seoul_space_verify/material_transparency_cache.rb`: 재질 및 Texture Alpha 판정 캐시
- `seoul_space_verify/ui/main_dialog.rb`: 하나만 유지되는 메인 점검 창
- `seoul_space_verify/ui/shared/dialog_guard.js`: 드래그, 외부 파일 드롭, 우클릭 방지
