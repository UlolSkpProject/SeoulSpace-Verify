# SeoulSpace Verify

SketchUp 2026용 공간 모델 검증 확장 프로그램입니다.

현재는 단일 실행 명령과 Modeling, RM, Bounding Box, 모델 전체 미사용 항목 점검 기능을 포함합니다.

## Modeling / RM 점검

창 헤더에는 현재 모델 파일명이 표시됩니다. 그 아래에서 SketchUp Group을 하나씩 선택해 Modeling, RM, Bounding Box 역할에 각각 지정합니다. 지정된 역할의 검사 체크박스가 활성화되며, 체크한 검사는 Modeling → RM → Bounding Box 순서로 실행됩니다. 세 검사 카드는 가로로 배치되고, 완료된 결과가 있는 카드만 하단의 `결과 보기` 버튼으로 모달을 열 수 있습니다. `점검 실행`은 검사 카드 영역 안에 있으며, 실행 중에는 진행 상황을 모달에 표시합니다.

1. `Solid여부 확인`: 모든 말단 Entity(Group 또는 ComponentInstance)의 Solid 여부와 비정상 위치의 raw geometry 확인
2. `재질 검사`: 앞면 Material 누락과 Group, Edge Material을 확인합니다. Modeling은 불투명 앞면의 불필요한 뒷면 Material을, RM은 뒷면 Material 누락을 확인합니다.
3. `Edge 검사`: Edge Material, 재질·Texture Mapping 경계의 Soft Edge, coplanar Face 사이의 불필요 Edge 확인
4. `태그 확인`: 태그 형식·카탈로그 유효성·적용 위치·상하위 충돌 확인
5. `Face 방향 검사`: 말단 Solid Entity의 Reversed Face 확인
6. `Solid 겹침 검사`: 말단 Solid Entity 사이의 체적 Overlap 확인
7. RM의 `Modeling과 겹침 검사`: 공간 구분에 따라 문·창문·계단·기타공간 RM이 구조 및 이동시설 Modeling Solid와 겹치는지 확인

모델링 계층의 말단 Entity는 Solid Group 또는 Solid ComponentInstance를 허용하며, Face와 Edge는 말단 Entity 내부에서만 허용합니다. Non-Solid ComponentInstance는 Definition 내부 계층을 계속 검사합니다. Component Definition이 여러 번 배치된 경우 Solid·Raw Geometry·Face 방향·Edge 오류는 고유 Definition geometry 기준으로 한 번만 집계하고 결과에 전체 배치 경로를 표시합니다. Transform, 표시 상태, Tag, Solid 겹침은 Instance별로 검사합니다.

Group 선택 아래의 `점검 항목 선택` 카드에서 Modeling, RM, BB의 규칙을 각각 선택할 수 있습니다. 세 카드 아래에는 모델 전체를 대상으로 하는 한 줄짜리 `미사용 항목 확인` 카드가 있습니다. Modeling과 RM은 Solid여부, 재질, Edge, 태그 검사가 기본 선택되고, Face 방향 검사와 Solid 겹침 검사 및 미사용 항목 확인은 기본 해제됩니다. 검사할 카드마다 하나 이상의 항목을 선택해야 `점검 실행`을 누를 수 있으며, 선택하지 않은 규칙은 검사 단계, Progress, 결과 Card에서 제외됩니다.

Solid 겹침 검사 카드의 범위 선택은 기본값인 `전체`와 `표시된 Solid만`을 제공합니다. `표시된 Solid만`은 숨긴 Group, 숨긴 상위 Group, 꺼진 Tag 또는 Tag Folder에 속한 말단 Solid를 후보에서 제외합니다.

점검 항목 상단의 공간 구분은 Modeling/RM `태그 확인`과 RM의 `Modeling과 겹침 검사`가 공유합니다. 이들 항목을 실행하려면 `지하철` 또는 `공공기관`을 선택해야 합니다. 겹침 검사는 모든 `IS` Modeling Tag를 검사하며, 지하철은 `MV_FC_02` 계단과 `MV_FC_03` 에스컬레이터를, 공공기관은 `MV_FC_01` 계단과 `MV_FC_03` 에스컬레이터를 추가로 검사합니다. `공공기관`은 공용 객체코드표의 `공공시설건물` 구분과 동일하게 처리합니다.

각 검사 유형의 상위 체크박스를 해제하면 해당 하위 점검 항목도 비활성화됩니다. RM의 `Modeling과 겹침 검사`와 Bounding Box의 `Bounds 일치`는 Modeling Group이 지정된 경우에만 활성화됩니다. Bounding Box의 나머지 항목은 Modeling Group 없이도 실행할 수 있습니다.

태그 확인은 `%APPDATA%/SketchUp/SketchUp 2026/SketchUp/SeoulSpace/tag_catalog.json`만 공식 객체코드표로 사용합니다. 파일이 있으면 선택한 공간 구분의 전체 코드 유효성을 검사하고, 없으면 `층층_분류1_분류2` 형식만 검사합니다. 파일이 있지만 읽거나 해석할 수 없으면 카탈로그 오류로 판정합니다. 일반 태그는 층별 분류 Group에 적용하는 것을 권장하며 바로 아래 세부 Group에도 적용할 수 있습니다. Modeling의 분류1 `FF` 소방 POI 태그는 소방 POI Group 아래 시설 분류 Group에 적용하는 것을 권장하며, 그 바로 아래 세부 Group에도 적용할 수 있습니다.

점검은 항목별 비동기 단계로 실행되어 완료된 검사 Card부터 표시합니다. Face 방향 검사는 말단 Solid Group 또는 Solid Component Definition의 로컬 Face를 고유 geometry당 한 번 검사합니다. 미러링된 Component Instance는 허용하며 Instance Transformation을 Face 방향 판정에 적용하지 않습니다. Solid 겹침 검사는 Native 체적 교차 후 최대 내접구 직경을 기준으로 분류합니다. 직경이 0.05 미만이면 Thin으로 제외하고, 0.1 이상이 확정되면 Direct Overlap으로 즉시 판정합니다. 그 사이 또는 수치적으로 불확실한 후보만 SketchUp Boolean 2차 검증으로 넘깁니다. 임계값은 모델 길이 단위 기준으로 적용하며 원본 Solid는 변경하지 않습니다.

실행 중 `검사 취소`를 누르면 임시 Boolean 검사 Group을 정리하고 완료된 단계까지의 결과를 표시합니다. 일부만 실행되었거나 아직 시작하지 않은 점검 항목은 결과에서 `취소됨`으로 표시합니다.

RM과 Modeling의 겹침 검사는 `기타공간 RM → 문 RM → 창문 RM → 계단 RM` 순서로 처리합니다. Native Direct Overlap은 2차 검증 없이 확정하고, 나머지 후보에 대해서만 전체 Solid를 미리 복사하지 않고 AABB 후보에 포함된 Shell을 지연 생성해 SketchUp `intersect`로 검증합니다. 각 RM 종류가 끝날 때 해당 종류의 임시 Shell을 해제합니다.

겹침 결과는 Error와 Warning을 별도 결과 카드로 표시하며 Error 카드가 먼저 나옵니다. `기타공간·계단 RM ↔ 구조/창문(IS_WD)`은 Warning, `문 RM ↔ 구조/문(IS_DR)`과 `창문 RM ↔ 구조/창문(IS_WD)`은 정상으로 제외하고, 그 밖의 겹침과 Boolean 검사 실패는 Error로 판정합니다.

Modeling 검사에서는 앞면 재질의 `alpha`가 `1.0` 미만이거나 32bpp Texture에 `255` 미만의 Alpha 픽셀이 있으면 투명 재질로 판단하며, 이 경우 뒷면 Material을 허용합니다. RM 검사는 투명 여부와 관계없이 각 Face의 뒷면 Material 누락을 확인합니다.

Material 결과는 앞면, Group, Edge, 뒷면 항목으로 구분합니다. ComponentInstance Material은 배치 상태로 허용하며 Group Material 정리 대상에 포함하지 않습니다. Definition 소유 Face·Edge 오류는 고유 Entity 수로 집계합니다. 불필요 Edge는 같은 Definition의 모든 Material 배치 조건에서 제거해도 안전할 때만 자동 제거 대상으로 판정합니다. Edge Material 제거 작업은 SketchUp Undo로 되돌릴 수 있습니다.

- Solid여부 확인의 허용되지 않는 객체, Face 방향 검사, 태그 검사, 앞면 Material 누락, 뒷면 Material, Raw Geometry 오류를 클릭하면 해당 Group 편집 경로로 들어갑니다.
- Solid 겹침 오류를 클릭하면 해당 두 Solid만 표시하고, Boolean 교차 결과를 붉은 반투명 3D Overlay와 경계선으로 표시합니다. 선택된 카드를 다시 클릭하거나 다른 UI 영역을 클릭하거나 점검 Dialog를 닫으면 Overlay가 제거됩니다.
- 앞면 재질 누락 오류를 클릭하면 해당 Face가 속한 Group으로 진입해 오류 Face를 선택하고, 선택 Face의 Vertex만 점 Overlay로 표시합니다. Overlay 제거 조건은 Solid 겹침 Overlay와 동일합니다.
- Modeling의 불필요한 뒷면 Material은 항목별 제거와 일괄 제거를 지원합니다.
- Group Material은 항목별 상속과 일괄 상속을 지원합니다. 상속 전 확인 모달을 표시합니다.
- Group Material 상속은 재질 없는 하위 Group을 통과해 재질 없는 Face까지 이어지며, 별도 재질이 있는 하위 Group부터는 해당 재질을 사용합니다. 투명 재질은 앞면와 뒷면 양쪽에, 불투명 재질은 앞면에만 적용합니다. 상속 후 Group Material은 기본 재질로 변경됩니다.
- Component Definition 내부 Group Material도 Definition당 한 번 상속하며, ComponentInstance에 직접 적용된 Material은 배치별 상태로 유지합니다.
- 앞면 Material 누락은 Face 자체와 모든 상위 Group에 상속 가능한 재질이 없을 때만 오류로 판정합니다.

Raw Geometry 오류를 클릭하면 해당 Group을 편집 경로로 엽니다. 다른 UI 영역을 클릭하거나 점검 창을 닫으면 기존 편집 경로와 선택 상태를 복원합니다.

## 미사용 항목 확인

특정 Group과 무관하게 모델 전체의 Orphan Component Definition, 미사용 재질, 미사용 태그, 미사용 Environment, 미사용 Style을 확인합니다. Environment는 현재 모델 또는 Environment 저장을 활성화한 Scene에서 참조하는 항목을 사용 중으로 판정하고, Style은 현재 선택 Style 또는 Style 저장을 활성화한 Scene에서 참조하는 항목을 사용 중으로 판정합니다.

Orphan Definition은 상세 항목 없이 개수만 표시하고 결과에서 전체를 한 번에 Purge합니다. 재질, 태그, Environment, Style은 항목별 체크박스와 전체 선택을 제공하며 선택한 후보만 제거합니다. 제거 직전에 참조 상태를 다시 검사하므로 검사 이후 사용되기 시작한 항목은 제거하지 않습니다. 모든 제거 작업은 SketchUp Undo로 되돌릴 수 있습니다.

## Bounding Box 점검

상단 Group 선택 영역에서 Bounding Box와 Modeling 그룹을 각각 지정합니다. SketchUp 선택을 바꿔도 지정한 Group은 유지되며, Bounding Box 검사는 두 Group이 모두 지정되어야 실행할 수 있습니다.

1. `SolidGroup AABB`: Bounding Box가 Solid Group이고 X, Y, Z축에 정렬된 직육면체인지 확인
2. `불필요 재질 검사`: Face 앞·뒷면과 Edge에 재질이 없는지 확인하고, 오류 시 일괄 제거 지원
3. `중심 좌표 확인`: Bounding Box 중심의 X, Y 좌표가 0, 0인지 확인
4. `태그 확인`: Bounding Box Group에 이름이 정확히 `boundingbox`인 태그가 지정됐는지 확인. 없거나 다른 태그면 실패하며, 결과의 `태그 생성·부여` 버튼으로 기존 태그를 재사용하거나 새로 생성해 Group에 지정
5. `Bounds 일치`: 하위 Group의 변환을 누적해 실제 Face/Edge 정점을 월드 좌표로 변환하고, 그 정점에서 계산한 Modeling AABB가 Bounding Box와 일치하는지 확인

좌표와 Bounds 비교에는 0.01 mm 허용오차를 적용합니다. 재질 제거와 태그 지정 작업은 SketchUp Undo로 되돌릴 수 있습니다.

Bounding Box 중심 X/Y가 (0, 0)이 아니면 결과 카드에 `0,0으로 이동` 버튼이 표시됩니다. Modeling, RM, Bounding Box Group을 모두 지정한 경우에만 버튼이 활성화되며, Bounding Box 중심을 원점으로 보내는 동일한 월드 X/Y 이동을 세 Group에 적용합니다. Z 좌표와 Group 간 상대 위치는 유지하고, 이동 작업은 SketchUp Undo로 되돌릴 수 있습니다.

## 구조

```text
SeoulSpaceVerify/
├── seoul_space_verify.rb
├── seoul_space_verify/
│   ├── core.rb
│   ├── app/
│   │   └── application.rb
│   ├── inspectors/
│   │   ├── modeling_inspector.rb
│   │   ├── bounding_box_inspector.rb
│   │   ├── unused_items_inspector.rb
│   │   ├── solid_overlap_inspector.rb
│   │   └── rm_door_adjacency_inspector.rb
│   ├── services/
│   │   ├── material_transparency_cache.rb
│   │   ├── model_focus_service.rb
│   │   ├── modeling_material_service.rb
│   │   ├── face_vertex_overlay.rb
│   │   └── overlap_overlay.rb
│   ├── domain/
│   │   ├── model_building_type.rb
│   │   └── rm_modeling_tag_catalog.rb
│   ├── bridges/
│   │   ├── native_bridge.rb
│   │   └── orientation_native_bridge.rb
│   ├── native/
│   │   ├── shared/
│   │   │   └── third_party/
│   │   │       ├── ruby/
│   │   │       └── manifold/
│   │   ├── overlap/
│   │   │   ├── CMakeLists.txt
│   │   │   ├── include/
│   │   │   ├── src/
│   │   │   └── test/
│   │   └── orientation/
│   │       ├── CMakeLists.txt
│   │       ├── include/
│   │       ├── src/
│   │       └── test/
│   ├── icons/
│   │   └── verify.svg
│   └── ui/
│       ├── seoul_space_toolbar.rb
│       ├── main_dialog.rb
│       ├── main/
│       │   ├── index.html
│       │   ├── style.css
│       │   └── app.js
│       └── shared/
│           └── dialog_guard.js
└── test/
```

- `seoul_space_verify.rb`: SketchUp 확장 등록용 로더
- `seoul_space_verify/core.rb`: Extension 초기화, 메뉴/툴바 등록 및 종료 시 Native Session 정리
- `app/application.rb`: SketchUp 선택 항목과 점검 실행 연결
- `inspectors/`: Modeling, RM, Bounding Box 및 개별 검증 규칙
- `services/`: 모델 Focus, Material 처리, Overlay 등 상태/동작 서비스
- `domain/`: 공간 구분과 RM/Modeling Tag 규칙
- `bridges/`: Ruby와 Native SO 사이의 Batch/Session 인터페이스
- `native/overlap/`: Manifold 기반 Solid Overlap Native backend
- `native/orientation/`: Reversed Face 전용 Native backend
- `native/shared/third_party/`: Native backend가 공유하는 Ruby/Manifold 의존성
- `ui/`: SketchUp Dialog, Toolbar 및 Web UI
