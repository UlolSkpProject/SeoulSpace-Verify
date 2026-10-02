# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/modeling_inspector'

module SeoulSpaceVerify
  module NativeBridge
    class << self
      def load_modeling_batch(contexts)
        @test_modeling_count = Array(contexts).length
      end

      def load_rm_batch(contexts)
        @test_rm_count = Array(contexts).length
      end

      def start_check(type)
        @test_check_type = type.to_s
        true
      end

      def get_progress
        total = case @test_check_type
                when 'modeling'
                  @test_modeling_count.to_i * (@test_modeling_count.to_i - 1) / 2
                when 'rm'
                  @test_rm_count.to_i * (@test_rm_count.to_i - 1) / 2
                else
                  @test_modeling_count.to_i * @test_rm_count.to_i
                end
        { current: total, total: total, running: false, completed: true, overlap_keys: [] }
      end

      def release_solid_pools
        true
      end

      def get_overlap(_type, _pair_key)
        nil
      end

      def clear_session
        @test_modeling_count = 0
        @test_rm_count = 0
        @test_check_type = nil
        true
      end
    end
  end
end

class ModelingInspectorTest < Minitest::Test
  FakeEntity = Struct.new(
    :typename,
    :name,
    :persistent_id,
    :material,
    :back_material,
    :entities,
    :manifold,
    :hidden,
    :layer,
    :softened,
    :smoothed,
    :faces,
    :normal,
    :definition,
    :erased,
    keyword_init: true
  ) do
    def manifold?
      manifold == true
    end

    def hidden?
      hidden == true
    end

    def soft?
      softened == true
    end

    def soft=(value)
      self.softened = value == true
    end

    def smooth?
      smoothed == true
    end

    def smooth=(value)
      self.smoothed = value == true
    end

    def valid?
      erased != true
    end

    def erase!
      self.erased = true
    end
  end

  FakeNormal = Struct.new(:axis) do
    def parallel?(other)
      axis.abs == other.axis.abs
    end
  end

  FakeColor = Struct.new(:red, :green, :blue)

  FakeLayer = Struct.new(:visible, :name, :color) do
    def visible?
      visible != false
    end
  end

  FakeMaterial = Struct.new(:alpha, :texture, :use_alpha, keyword_init: true) do
    def use_alpha?
      use_alpha == true
    end
  end

  FakeTexture = Struct.new(:image, :image_rep_calls, keyword_init: true) do
    def image_rep
      self.image_rep_calls ||= 0
      self.image_rep_calls += 1
      image
    end
  end

  FakeImageRep = Struct.new(
    :bits_per_pixel,
    :width,
    :height,
    :row_padding,
    :data,
    keyword_init: true
  )

  def setup
    @next_id = 0
    @inspector = SeoulSpaceVerify::ModelingInspector.new
  end

  class FakeOrientationNativeBridge
    attr_reader :contexts, :clear_count, :started

    def initialize(available: true, progresses: nil, &result_provider)
      @available = available
      @progresses = progresses
      @result_provider = result_provider || ->(_contexts) { {} }
      @clear_count = 0
    end

    def available?
      @available
    end

    def load_batch(contexts)
      @contexts = Array(contexts)
      @contexts.length
    end

    def start_check
      @started = true
    end

    def get_progress
      return @progresses.shift if @progresses && @progresses.length > 1

      @progresses&.first || {
        current: @contexts.length,
        total: @contexts.length,
        running: false,
        completed: true,
        worker_count: 1,
        elapsed_ms: 1
      }
    end

    def get_results
      @result_provider.call(@contexts)
    end

    def clear_session
      @clear_count += 1
      true
    end
  end

  FakeUVPoint = Struct.new(:x, :y, :z)
  FakeUVVertex = Struct.new(:position)
  FakeUVLoop = Struct.new(:vertices)

  class FakeUVHelper
    def initialize(mapping)
      @mapping = mapping
    end

    def get_front_UVQ(point)
      u, v = @mapping.call(point)
      FakeUVPoint.new(u, v, 1.0)
    end
  end

  class FakeEntities < Array
    attr_reader :erase_batches

    def initialize(values = [])
      super()
      concat(values)
      @erase_batches = []
    end

    def erase_entities(entities)
      batch = Array(entities).dup
      @erase_batches << batch
      batch.each(&:erase!)
      delete_if { |entity| batch.include?(entity) }
      nil
    end
  end

  class FakeUVFace
    attr_reader :material, :normal, :outer_loop

    def initialize(material, normal, &mapping)
      @material = material
      @normal = normal
      @mapping = mapping
      @outer_loop = FakeUVLoop.new([
        FakeUVVertex.new(FakeUVPoint.new(0.0, 0.0, 0.0)),
        FakeUVVertex.new(FakeUVPoint.new(2.0, 0.0, 0.0)),
        FakeUVVertex.new(FakeUVPoint.new(0.0, 3.0, 0.0))
      ])
    end

    def get_UVHelper(_front, _back, *_writer)
      FakeUVHelper.new(@mapping)
    end
  end

  FakeDefinition = Struct.new(:name, :persistent_id, :entities, keyword_init: true)

  def test_rule_titles_and_descriptions_match_inspection_card_copy
    definitions = SeoulSpaceVerify::ModelingInspector::RULE_DEFINITIONS

    assert_equal %i[solid_leaf material edge tag door_contact reversed_face solid_overlap rm_modeling_overlap],
                 definitions.keys
    assert_equal ['Solid여부 확인', ''], definitions.fetch(:solid_leaf).values_at(:title, :description)
    assert_equal ['재질 검사', 'Face와 Group에 적용된 재질 확인'],
                 definitions.fetch(:material).values_at(:title, :description)
    assert_equal ['Edge 검사', 'Material, Soft Edge, 불필요 Edge 확인'],
                 definitions.fetch(:edge).values_at(:title, :description)
    assert_equal ['태그 확인', ''], definitions.fetch(:tag).values_at(:title, :description)
    assert_equal ['Face 방향 검사', 'Reversed Face 확인'],
                 definitions.fetch(:reversed_face).values_at(:title, :description)
    assert_equal ['Solid 겹침 검사', ''],
                 definitions.fetch(:solid_overlap).values_at(:title, :description)
    assert_equal ['Modeling과 겹침 검사', 'RM과 모델링간의 검사'],
                 definitions.fetch(:rm_modeling_overlap).values_at(:title, :description)
    assert_equal ['Door 검사', 'Door가 접하는 RM 개수 확인'],
                 definitions.fetch(:door_contact).values_at(:title, :description)
  end

  def test_tag_rule_accepts_recommended_depth_two_tag_without_catalog
    category = group('계단', entities: [], layer: FakeLayer.new(true, 'F01F01_MV_FC_02'))
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_invalid_tag_issue_includes_its_scene_tree_color_badge
    invalid_tag = FakeLayer.new(true, 'INVALID TAG', FakeColor.new(12, 34, 56))
    category = group('벽', entities: [], layer: invalid_tag)
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    invalid_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_invalid' }

    assert_equal [
      { name: 'INVALID TAG', color: 'rgb(12,34,56)' }
    ], invalid_check[:items].first[:tag_badges]
  end

  def test_tag_rule_treats_components_as_group_hierarchy_nodes
    tag = FakeLayer.new(true, 'F01F01_IS_WL')
    child_definition = FakeDefinition.new(name: 'Wall part', persistent_id: 802, entities: [])
    children = 2.times.map do
      entity('ComponentInstance', definition: child_definition, layer: tag)
    end
    category_definition = FakeDefinition.new(
      name: 'Wall category',
      persistent_id: 801,
      entities: children
    )
    category = entity('ComponentInstance', definition: category_definition)
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    merge_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_merge_available' }

    assert result[:passed]
    assert_equal 1, result[:warning_count]
    assert_equal category.persistent_id, merge_check[:items].first[:entity_id]
    assert_equal 'Modeling / 지상1층 / Wall category', merge_check[:items].first[:path]
  end

  def test_tag_rule_warns_when_identical_depth_three_tags_can_be_merged
    first = group('그룹1', entities: [], layer: FakeLayer.new(true, 'F01F01_MV_FC_02'))
    second = group('그룹2', entities: [], layer: FakeLayer.new(true, 'F01F01_MV_FC_02'))
    category = group('계단', entities: [first, second])
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert result[:passed]
    assert_equal 1, result[:warning_count]
    assert_equal 0, result[:error_count]
    assert_includes all_issue_codes(result), 'tag_merge_available'
  end

  def test_tag_rule_reports_parent_child_tag_conflict
    child = group(
      '그룹1',
      entities: [],
      layer: FakeLayer.new(true, 'F01F01_IS_DR', FakeColor.new(18, 52, 86))
    )
    category = group(
      '계단',
      entities: [child],
      layer: FakeLayer.new(true, 'F01F01_MV_FC_02', FakeColor.new(230, 210, 25))
    )
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    refute result[:passed]
    assert_includes all_issue_codes(result), 'tag_conflict'
    conflict_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_conflict' }
    assert_equal 1, conflict_check[:items].length
    assert_equal category.persistent_id, conflict_check[:items].first[:entity_id]
    assert_equal [
      { name: 'F01F01_MV_FC_02', color: 'rgb(230,210,25)' },
      { name: 'F01F01_IS_DR', color: 'rgb(18,52,86)' }
    ], conflict_check[:items].first[:tag_badges]
  end

  def test_non_fire_deep_tags_matching_each_parent_are_recursively_mergeable
    tag = FakeLayer.new(true, 'F01F01_IS_WL')
    depth_five = group('상세 5', entities: [], layer: tag)
    depth_four = group('상세 4', entities: [depth_five], layer: tag)
    depth_three = group('상세 3', entities: [depth_four], layer: tag)
    category = group('벽', entities: [depth_three], layer: tag)
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)
    merge_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_merge_available' }

    assert result[:passed]
    assert_equal 0, result[:error_count]
    assert_equal 1, result[:warning_count]
    assert_equal 1, codes.count('tag_merge_available')
    refute_includes codes, 'tag_location'
    assert_equal category.persistent_id, merge_check[:items].first[:entity_id]
  end

  def test_non_fire_deep_tag_under_untagged_parent_is_recursively_mergeable
    tag = FakeLayer.new(true, 'F01F01_IS_WL')
    depth_five = group('상세 5', entities: [], layer: tag)
    depth_four = group('상세 4', entities: [depth_five])
    depth_three = group('상세 3', entities: [depth_four], layer: tag)
    category = group('벽', entities: [depth_three], layer: tag)
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)
    merge_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_merge_available' }

    assert result[:passed]
    assert_equal 2, result[:warning_count]
    assert_equal 2, codes.count('tag_merge_available')
    refute_includes codes, 'tag_location'
    assert_includes merge_check[:items].map { |item| item[:entity_id] }, depth_four.persistent_id
  end

  def test_same_child_tags_are_mergeable_at_any_nested_group_or_component_level
    tag = FakeLayer.new(true, 'F01F01_IS_DR')
    component_definition = FakeDefinition.new(name: 'Component1', persistent_id: 813, entities: [])
    children = [
      group('Group1', entities: [], layer: tag),
      group('Group2', entities: [], layer: tag),
      entity('ComponentInstance', definition: component_definition, layer: tag)
    ]
    merge_parent = group('Group', entities: children)
    category = group('2F문', entities: [merge_parent], layer: tag)
    floor = group('2F', entities: [category])
    root = group('모델링', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)
    merge_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_merge_available' }

    assert result[:passed]
    assert_equal 1, result[:warning_count]
    assert_equal 1, codes.count('tag_merge_available')
    refute_includes codes, 'tag_location'
    assert_equal merge_parent.persistent_id, merge_check[:items].first[:entity_id]
  end

  def test_depth_zero_and_one_tags_are_never_merge_candidates
    tag = FakeLayer.new(true, 'F01F01_IS_WL')
    category = group('벽', entities: [], layer: tag)
    floor = group('2F', entities: [category], layer: tag)
    root = group('모델링', entities: [floor], layer: tag)

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)

    refute result[:passed]
    assert_equal 2, codes.count('tag_location')
    refute_includes codes, 'tag_merge_available'
  end

  def test_fire_poi_deep_tags_matching_each_parent_are_recursively_mergeable
    tag = FakeLayer.new(true, 'F01F01_FF_HY_01')
    depth_six = group('소방 상세 6', entities: [], layer: tag)
    depth_five = group('소방 상세 5', entities: [depth_six], layer: tag)
    depth_four = group('소방 상세 4', entities: [depth_five], layer: tag)
    facility = group('소화전', entities: [depth_four], layer: tag)
    fire_container = group('소방 POI', entities: [facility])
    floor = group('지상1층', entities: [fire_container])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)
    merge_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_merge_available' }

    assert result[:passed]
    assert_equal 0, result[:error_count]
    assert_equal 1, result[:warning_count]
    assert_equal 1, codes.count('tag_merge_available')
    refute_includes codes, 'tag_location'
    assert_equal facility.persistent_id, merge_check[:items].first[:entity_id]
  end

  def test_tag_rule_groups_valid_child_conflicts_by_parent_even_with_an_invalid_sibling
    children = [
      group('기타', entities: []),
      group('기타', entities: [], layer: FakeLayer.new(true, 'F03F03_IP_RM_23')),
      group('기타', entities: [], layer: FakeLayer.new(true, 'F04F04_RM_DR')),
      group('기타', entities: [], layer: FakeLayer.new(true, 'F03F03_RM_WD')),
      group('기타', entities: [], layer: FakeLayer.new(true, 'boundingbox')),
      group('기타', entities: [], layer: FakeLayer.new(true, 'F03F03_IP_RM_23'))
    ]
    category = group(
      '기타',
      entities: children,
      layer: FakeLayer.new(true, 'B01B01_ET_FC_01')
    )
    floor = group('지하1층', entities: [category])
    root = group('MD', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)
    conflict_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_conflict' }

    assert_equal 1, codes.count('tag_conflict')
    assert_equal 1, codes.count('tag_invalid')
    refute_includes codes, 'tag_merge_available'
    assert_equal 1, conflict_check[:items].length
    assert_equal category.persistent_id, conflict_check[:items].first[:entity_id]
    assert_includes conflict_check[:items].first[:message], 'F03F03_IP_RM_23'
    assert_includes conflict_check[:items].first[:message], 'F04F04_RM_DR'
    assert_includes conflict_check[:items].first[:message], 'F03F03_RM_WD'
  end

  def test_tag_rule_shifts_recommended_depth_for_fire_poi
    fire_group = group('소화전', entities: [], layer: FakeLayer.new(true, 'F01F01_FF_HY_01'))
    poi_container = group('이름 변경 가능', entities: [fire_group])
    floor = group('지상1층', entities: [poi_container])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert result[:passed]
    assert_equal 0, result[:issue_count]

    fire_group.layer = nil
    leaf = group('그룹1', entities: [], layer: FakeLayer.new(true, 'F01F01_FF_HY_01'))
    fire_group.entities << leaf
    warning = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert warning[:passed]
    assert_equal 1, warning[:warning_count]
    assert_includes all_issue_codes(warning), 'tag_merge_available'
  end

  def test_tag_rule_rejects_forbidden_depths_and_does_not_merge_ff_to_depth_two
    fire_child = group('소화전', entities: [], layer: FakeLayer.new(true, 'F01F01_FF_HY_01'))
    wrong_fire_parent = group(
      'POI 컨테이너',
      entities: [fire_child],
      layer: FakeLayer.new(true, 'F01F01_FF_HY_01')
    )
    floor = group(
      '지상1층',
      entities: [wrong_fire_parent],
      layer: FakeLayer.new(true, 'F01F01_IS_WL')
    )
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    codes = all_issue_codes(result)

    assert_equal 2, codes.count('tag_location')
    refute_includes codes, 'tag_merge_available'
  end

  def test_rm_tag_rule_keeps_ff_on_the_normal_depth_two_rule
    category = group('방재시설 RM', entities: [], layer: FakeLayer.new(true, 'F01F01_FF_HY_01'))
    floor = group('지상1층', entities: [category])
    root = group('RM', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'rm', 'all', nil, [], 'subway'
    )

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_tag_rule_reports_incomplete_depth_three_assignment
    tagged = group('그룹1', entities: [], layer: FakeLayer.new(true, 'F01F01_IS_WL'))
    untagged = group('그룹2', entities: [])
    category = group('벽', entities: [tagged, untagged])
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert_includes all_issue_codes(result), 'tag_missing'
    assert_equal 1, result[:error_count]
  end

  def test_tag_rule_groups_different_child_tags_into_one_parent_conflict
    first_tag = FakeLayer.new(true, 'F01F01_IS_WL')
    second_tag = FakeLayer.new(true, 'F01F01_IS_DR')
    children = [
      group('Wall A', entities: [], layer: first_tag),
      group('Wall B', entities: [], layer: first_tag),
      group('Door', entities: [], layer: second_tag)
    ]
    category = group('Category', entities: children)
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    conflict_check = result[:rules].first[:checks].find { |check| check[:id] == 'tag_conflict' }

    assert_equal 1, conflict_check[:count]
    assert_equal 1, conflict_check[:items].length
    assert_equal category.persistent_id, conflict_check[:items].first[:entity_id]
    assert_includes conflict_check[:items].first[:message], 'F01F01_IS_WL'
    assert_includes conflict_check[:items].first[:message], 'F01F01_IS_DR'
  end

  def test_tag_rule_reports_missing_depth_two_group
    floor_without_category = group('지상1층', entities: [])
    root = group('Modeling', entities: [floor_without_category])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert_includes all_issue_codes(result), 'tag_missing'
  end

  def test_tag_rule_uses_catalog_when_present_and_reports_invalid_catalog_file
    categories = [{
      'division' => '지하철',
      'major_code' => 'IS',
      'minor_code' => 'WL',
      'minor_category' => '벽'
    }]
    category = group('계단', entities: [], layer: FakeLayer.new(true, 'F01F01_MV_FC_02'))
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])
    catalog = SeoulSpaceVerify::RmModelingTagCatalog.new(categories, source: 'tag_catalog.json')

    invalid_tag = inspector_with_tag_catalog(catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    assert_includes all_issue_codes(invalid_tag), 'tag_invalid'

    broken_catalog = SeoulSpaceVerify::RmModelingTagCatalog.new(
      [], source: :invalid, error: 'JSON parse error'
    )
    catalog_error = inspector_with_tag_catalog(broken_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    assert_equal ['tag_catalog_error'], all_issue_codes(catalog_error)
  end

  def test_tag_rule_accepts_legacy_catalog_without_catalog_error_predicate
    legacy_catalog_class = Class.new(SeoulSpaceVerify::RmModelingTagCatalog) do
      undef_method :catalog_error?
      undef_method :parse_tag
      undef_method :valid_tag?
    end
    catalog = legacy_catalog_class.new([], source: :fallback)
    category = group('계단', entities: [], layer: FakeLayer.new(true, 'F01F01_MV_FC_02'))
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_overlap_overlay_cache_is_kept_separately_for_modeling_and_rm
    root = group('Root', entities: [])
    @inspector.begin_inspection(root, [], ['material'], 'modeling')
    @inspector.instance_variable_get(:@overlap_geometry_cache)['1:2'] = :modeling_geometry
    @inspector.begin_inspection(root, [], ['material'], 'rm')
    @inspector.instance_variable_get(:@overlap_geometry_cache)['1:2'] = :rm_geometry

    assert_equal :modeling_geometry, @inspector.overlap_geometry(%w[2 1], 'modeling')
    assert_equal :rm_geometry, @inspector.overlap_geometry(%w[1 2], 'rm')
  end

  def test_overlap_overlay_cache_distinguishes_shared_definition_placements
    root = group('Root', entities: [])
    first_instance = entity('ComponentInstance', name: 'First placement')
    second_instance = entity('ComponentInstance', name: 'Second placement')
    shared_first = group('Shared A', entities: [])
    shared_second = group('Shared B', entities: [])
    @inspector.begin_inspection(root, [], ['material'], 'modeling')

    first_pair = [
      { group: shared_first, instance_path: [root, first_instance, shared_first] },
      { group: shared_second, instance_path: [root, first_instance, shared_second] }
    ]
    second_pair = [
      { group: shared_first, instance_path: [root, second_instance, shared_first] },
      { group: shared_second, instance_path: [root, second_instance, shared_second] }
    ]
    @inspector.send(:cache_overlap_geometry, *first_pair, :first_geometry)
    @inspector.send(:cache_overlap_geometry, *second_pair, :second_geometry)

    first_paths = first_pair.map do |context|
      context[:instance_path].map(&:persistent_id).join('.')
    end
    second_paths = second_pair.map do |context|
      context[:instance_path].map(&:persistent_id).join('.')
    end
    assert_equal :first_geometry, @inspector.overlap_geometry(first_paths, 'modeling')
    assert_equal :second_geometry, @inspector.overlap_geometry(second_paths, 'modeling')
  end

  def test_valid_group_hierarchy_passes
    face = entity('Face', material: :front)
    edge = entity('Edge')
    leaf = group(
      'Wall',
      entities: [face, edge],
      solid: true,
      layer: FakeLayer.new(true, 'F01F01_IS_WL')
    )
    floor = group('지상1층', entities: [leaf])
    root = group('Modeling', entities: [floor])

    result = @inspector.inspect(root)

    assert result[:passed]
    assert_equal 0, result[:issue_count]
    assert result[:rules].all? { |rule| rule[:count].zero? }
  end

  def test_all_requested_error_types_are_reported
    face = entity('Face', back_material: :back)
    edge = entity('Edge', material: :edge)
    text = entity('Text')
    component = entity('ComponentInstance', name: 'Window')
    leaf = group('Broken leaf', entities: [face, edge, text, component], solid: true)
    material_face = entity('Face', material: :front)
    material_group = group(
      'Painted Group',
      entities: [material_face],
      solid: true,
      material: :group
    )
    raw_face = entity('Face', material: :front)
    root = group('Modeling', entities: [leaf, material_group, raw_face])

    result = @inspector.inspect(root)
    rules = result[:rules].to_h { |rule| [rule[:id], rule] }

    refute result[:passed]
    assert_equal 3, rules.fetch('solid_leaf')[:count]
    assert_equal 3, rules.fetch('material')[:count]
    assert_equal 0, rules.fetch('edge')[:count]
    refute rules.key?('structure')

    solid_checks = rules.fetch('solid_leaf')[:checks].to_h { |check| [check[:id], check] }
    assert_equal %w[non_solid_leaf raw_geometry], solid_checks.keys
    assert_equal 'Non-Solid', solid_checks.fetch('non_solid_leaf')[:title]
    assert_equal 'Raw-Geometry (Edge, Face)', solid_checks.fetch('raw_geometry')[:title]
    assert_equal 1, solid_checks.fetch('non_solid_leaf')[:count]
    assert_equal 2, solid_checks.fetch('raw_geometry')[:count]
    assert_equal 0, result[:warning_count]

    codes = all_issue_codes(result)
    %w[
      non_solid_leaf
      unpainted_front_face
      group_material
      back_face_material
      raw_geometry
    ].each { |code| assert_includes codes, code }
    refute_includes codes, 'annotation'

    edge_check = rules.fetch('edge')[:checks].find { |check| check[:id] == 'edge_material' }
    assert_equal 0, edge_check[:count]
    assert_empty edge_check[:items]

    raw_issue = solid_checks.fetch('raw_geometry')[:items].first
    assert_equal root.persistent_id.to_s, raw_issue[:focus_pid_path]

    non_solid_issue = solid_checks.fetch('non_solid_leaf')[:items].first
    assert_equal [root, leaf, component].map(&:persistent_id).join('.'),
                 non_solid_issue[:focus_pid_path]
    assert_equal '말단 Entity가 Solid가 아닙니다.', non_solid_issue[:message]

    material_items = rules.fetch('material')[:checks].flat_map { |check| check[:items] }
    front_issue = material_items.find { |item| item[:code] == 'unpainted_front_face' }
    back_issue = material_items.find { |item| item[:code] == 'back_face_material' }
    assert_equal [root, leaf].map(&:persistent_id).join('.'), front_issue[:focus_pid_path]
    assert_equal [root, leaf].map(&:persistent_id).join('.'), back_issue[:focus_pid_path]
  end

  def test_transparent_front_material_allows_back_material_and_is_cached
    image = FakeImageRep.new(
      bits_per_pixel: 32,
      width: 2,
      height: 1,
      row_padding: 0,
      data: [10, 20, 30, 255, 40, 50, 60, 128].pack('C*')
    )
    texture = FakeTexture.new(image: image, image_rep_calls: 0)
    material = FakeMaterial.new(alpha: 1.0, texture: texture, use_alpha: false)
    faces = 2.times.map { entity('Face', material: material, back_material: :back) }
    root = group('Transparent leaf', entities: faces, solid: true)

    result = @inspector.inspect(root)
    material_rule = result[:rules].find { |rule| rule[:id] == 'material' }

    assert_equal 0, material_rule[:count]
    assert_equal 1, texture.image_rep_calls
  end

  def test_opaque_front_material_reports_back_material
    image = FakeImageRep.new(
      bits_per_pixel: 32,
      width: 1,
      height: 1,
      row_padding: 0,
      data: [10, 20, 30, 255].pack('C*')
    )
    texture = FakeTexture.new(image: image, image_rep_calls: 0)
    material = FakeMaterial.new(alpha: 1.0, texture: texture, use_alpha: false)
    face = entity('Face', material: material, back_material: :back)
    root = group('Opaque leaf', entities: [face], solid: true)

    result = @inspector.inspect(root)
    codes = all_issue_codes(result)
    material = result[:rules].find { |rule| rule[:id] == 'material' }
    back_check = material[:checks].find { |check| check[:id] == 'back_face_material' }

    assert_includes codes, 'back_face_material'
    assert_equal [face.persistent_id], back_check[:entity_ids]
  end

  def test_rm_reports_missing_back_material_instead_of_unnecessary_back_material
    missing_back = entity('Face', material: :front)
    painted_back = entity('Face', material: :front, back_material: :back)
    root = group('RM', entities: [missing_back, painted_back], solid: true)

    result = @inspector.inspect(root, [], ['material'], 'rm')
    material = result[:rules].first
    check_ids = material[:checks].map { |check| check[:id] }
    missing_check = material[:checks].find do |check|
      check[:id] == 'missing_back_face_material'
    end

    assert_includes check_ids, 'missing_back_face_material'
    refute_includes check_ids, 'back_face_material'
    assert_equal 1, material[:count]
    assert_equal 1, missing_check[:count]
    assert_equal root.persistent_id, missing_check[:items].first[:entity_id]
    assert_equal [missing_back.persistent_id], missing_check[:items].first[:entity_ids]
    assert_equal root.persistent_id.to_s, missing_check[:items].first[:focus_pid_path]
  end

  def test_raw_geometry_focus_path_includes_existing_edit_path_and_nested_groups
    raw_face = entity('Face', material: :front)
    sibling = group('Sibling', entities: [entity('Face', material: :front)], solid: true)
    owner = group('Owner', entities: [sibling, raw_face])
    root = group('Modeling', entities: [owner])
    ancestor = group('Existing edit context', entities: [root])

    result = @inspector.inspect(root, [ancestor])
    solid_group = result[:rules].find { |rule| rule[:id] == 'solid_leaf' }
    raw_check = solid_group[:checks].find { |check| check[:id] == 'raw_geometry' }
    raw_issue = raw_check[:items].first

    assert_equal owner.persistent_id, raw_issue[:entity_id]
    assert_equal [raw_face.persistent_id], raw_issue[:entity_ids]
    assert_equal [ancestor, root, owner].map(&:persistent_id).join('.'), raw_issue[:focus_pid_path]
  end

  def test_raw_geometry_is_grouped_by_deepest_owner_group
    raw_face = entity('Face', material: :front)
    raw_edge = entity('Edge')
    child = group('Child', entities: [entity('Face', material: :front)], solid: true)
    owner = group('Owner', entities: [child, raw_face, raw_edge])
    root = group('Modeling', entities: [owner])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    rule = result[:rules].first
    raw_check = rule[:checks].find { |check| check[:id] == 'raw_geometry' }

    assert_equal 1, rule[:count]
    assert_equal 1, raw_check[:count]
    assert_equal 1, raw_check[:items].length
    issue = raw_check[:items].first
    assert_equal owner.persistent_id, issue[:entity_id]
    assert_equal [raw_face.persistent_id, raw_edge.persistent_id].sort, issue[:entity_ids].sort
    assert_equal 'Raw-Geometry (Edge, Face) 2개가 있습니다.', issue[:message]
    assert_equal [root, owner].map(&:persistent_id).join('.'), issue[:focus_pid_path]
  end

  def test_solid_group_rule_ignores_entities_outside_the_three_defined_checks
    leaf_invalid = entity('ConstructionPoint')
    leaf = group('Leaf', entities: [leaf_invalid], solid: true)
    hierarchy_invalid = entity('SectionPlane')
    annotation = entity('Text')
    root = group('Modeling', entities: [leaf, hierarchy_invalid, annotation])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    rule = result[:rules].first

    assert_equal 0, rule[:count]
    assert_equal %w[non_solid_leaf raw_geometry], rule[:checks].map { |check| check[:id] }
    assert rule[:checks].all? { |check| check[:count].zero? && check[:items].empty? }
  end

  def test_unpainted_front_face_is_ignored_when_group_material_can_be_inherited
    inherited_face = entity('Face')
    inherited_group = group(
      'Painted parent',
      entities: [inherited_face],
      solid: true,
      material: :inherited
    )
    missing_face = entity('Face')
    missing_group = group('No material parent', entities: [missing_face], solid: true)
    root = group('Modeling', entities: [inherited_group, missing_group])

    result = @inspector.inspect(root)
    material = result[:rules].find { |rule| rule[:id] == 'material' }
    front_check = material[:checks].find { |check| check[:id] == 'unpainted_front_face' }

    assert_equal 1, front_check[:count]
    assert_equal missing_group.persistent_id, front_check[:items].first[:entity_id]
    assert_equal [missing_face.persistent_id], front_check[:items].first[:entity_ids]
  end

  def test_missing_front_material_faces_are_grouped_by_deepest_owner_group
    missing_a = entity('Face')
    missing_b = entity('Face')
    group_a = group('Missing A', entities: [missing_a, missing_b], solid: true)
    missing_c = entity('Face')
    group_b = group('Missing B', entities: [missing_c], solid: true)
    root = group('Modeling', entities: [group_a, group_b])

    result = @inspector.inspect(root, [], ['material'])
    material = result[:rules].first
    front_check = material[:checks].find { |check| check[:id] == 'unpainted_front_face' }

    assert_equal 2, material[:count]
    assert_equal 2, front_check[:count]
    assert_equal 2, front_check[:items].length

    first = front_check[:items].find { |item| item[:entity_id] == group_a.persistent_id }
    second = front_check[:items].find { |item| item[:entity_id] == group_b.persistent_id }
    assert_equal [missing_a.persistent_id, missing_b.persistent_id].sort, first[:entity_ids].sort
    assert_equal [missing_c.persistent_id], second[:entity_ids]
    assert_equal '앞면 재질이 누락된 Face 2개가 있습니다.', first[:message]
  end

  def test_reversed_faces_are_grouped_by_solid_leaf
    reversed_faces = [
      entity('Face', material: :front),
      entity('Face', material: :front)
    ]
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) { |_group| reversed_faces }
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_inspector)
    leaf = group('Leaf', entities: reversed_faces, solid: true)
    root = group('Modeling', entities: [leaf])

    result = inspector.inspect(root)
    rule = result[:rules].find { |candidate| candidate[:id] == 'reversed_face' }

    assert_equal 1, rule[:count]
    assert_equal 'reversed_face', rule[:items].first[:code]
    assert_equal leaf.persistent_id, rule[:items].first[:entity_id]
    assert_equal reversed_faces.map(&:persistent_id), rule[:items].first[:entity_ids]
    assert_equal '뒤집힌 Face 2개가 있습니다.', rule[:items].first[:message]
    assert_equal [root, leaf].map(&:persistent_id).join('.'), rule[:items].first[:focus_pid_path]
  end

  def test_reversed_faces_are_checked_once_per_solid_component_definition
    reversed_face = entity('Face')
    definition = FakeDefinition.new(
      name: 'Shared Solid Definition',
      persistent_id: 940,
      entities: FakeEntities.new([reversed_face])
    )
    first = entity('ComponentInstance', name: 'First', definition: definition, manifold: true)
    second = entity('ComponentInstance', name: 'Mirrored', definition: definition, manifold: true)
    second.define_singleton_method(:transformation) { :mirrored_transform }
    root = group('Modeling', entities: [first, second])
    inspected = []
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) do |entity|
      inspected << entity
      [reversed_face]
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_inspector)

    result = inspector.inspect(root, [], ['reversed_face'])
    rule = result[:rules].first
    issue = rule[:items].first

    assert_equal [first], inspected
    assert_equal 1, rule[:count]
    assert_equal first.persistent_id, issue[:entity_id]
    assert_equal [root, first].map(&:persistent_id).join('.'), issue[:focus_pid_path]
    assert_equal [reversed_face.persistent_id], issue[:entity_ids]
    assert_equal 2, issue[:instance_count]
    assert_equal ['Modeling / First', 'Modeling / Mirrored'],
                 issue[:placements].map { |placement| placement[:path] }
  end

  def test_face_direction_only_inspects_solid_groups_and_solid_component_definitions
    open_definition = FakeDefinition.new(
      name: 'Open Definition',
      persistent_id: 943,
      entities: FakeEntities.new([entity('Face')])
    )
    open_component = entity('ComponentInstance', definition: open_definition)
    nested_solid = group('Nested Solid', entities: [entity('Face')], solid: true)
    assembly_definition = FakeDefinition.new(
      name: 'Assembly Definition',
      persistent_id: 944,
      entities: FakeEntities.new([nested_solid])
    )
    assembly = entity('ComponentInstance', definition: assembly_definition)
    root = group('Modeling', entities: [open_component, assembly])
    inspected = []
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) do |entity|
      inspected << entity
      []
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_inspector)

    inspector.inspect(root, [], ['reversed_face'])

    assert_equal [nested_solid], inspected
  end

  def test_face_material_findings_are_grouped_by_component_definition
    missing_front = entity('Face')
    unnecessary_back = entity('Face', material: :front, back_material: :back)
    definition = FakeDefinition.new(
      name: 'Shared Face Definition',
      persistent_id: 941,
      entities: FakeEntities.new([missing_front, unnecessary_back])
    )
    first = entity('ComponentInstance', name: 'First', definition: definition, manifold: true)
    second = entity('ComponentInstance', name: 'Second', definition: definition, manifold: true)
    root = group('Modeling', entities: [first, second])

    result = @inspector.inspect(root, [], ['material'])
    checks = result[:rules].first[:checks].to_h { |check| [check[:id], check] }
    front_issue = checks.fetch('unpainted_front_face')[:items].first
    back_issue = checks.fetch('back_face_material')[:items].first

    assert_equal 1, checks.fetch('unpainted_front_face')[:count]
    assert_equal 1, checks.fetch('back_face_material')[:count]
    assert_equal 2, front_issue[:instance_count]
    assert_equal 2, back_issue[:instance_count]
    assert_equal [unnecessary_back.persistent_id], checks.fetch('back_face_material')[:entity_ids]
  end

  def test_back_face_material_is_not_removed_when_shared_definition_has_transparent_variant
    transparent = FakeMaterial.new(alpha: 0.4, texture: nil, use_alpha: true)
    face = entity('Face', back_material: :back)
    definition = FakeDefinition.new(
      name: 'Mixed Material Definition',
      persistent_id: 942,
      entities: FakeEntities.new([face])
    )
    opaque_instance = entity(
      'ComponentInstance',
      name: 'Opaque',
      definition: definition,
      manifold: true,
      material: :opaque
    )
    transparent_instance = entity(
      'ComponentInstance',
      name: 'Transparent',
      definition: definition,
      manifold: true,
      material: transparent
    )
    root = group('Modeling', entities: [opaque_instance, transparent_instance])

    result = @inspector.inspect(root, [], ['material'])
    checks = result[:rules].first[:checks].to_h { |check| [check[:id], check] }

    assert_equal 0, checks.fetch('back_face_material')[:count]
    assert_equal 0, checks.fetch('group_material')[:count]
  end

  def test_modeling_edge_rule_reports_all_three_edge_checks_without_duplicates
    material_edge = entity('Edge', material: :edge)
    boundary_faces = [
      entity('Face', material: :first, normal: FakeNormal.new(1)),
      entity('Face', material: :second, normal: FakeNormal.new(-1))
    ]
    same_material_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(-1))
    ]
    soft_edge = entity('Edge', softened: true, smoothed: true, faces: boundary_faces)
    unnecessary_edge = entity('Edge', softened: true, faces: same_material_faces)
    leaf = group(
      'Leaf',
      entities: [entity('Face', material: :front), material_edge, soft_edge, unnecessary_edge],
      solid: true
    )
    root = group('Modeling', entities: [leaf])

    result = @inspector.inspect(root, [], ['edge'], 'modeling')
    rule = result[:rules].fetch(0)
    checks = rule[:checks].to_h { |check| [check[:id], check] }

    refute result[:passed]
    assert_equal 'edge', rule[:id]
    assert_equal 3, rule[:count]
    assert_equal 1, checks.fetch('edge_material')[:count]
    assert_equal 1, checks.fetch('soft_edge')[:count]
    assert_equal 1, checks.fetch('unnecessary_edge')[:count]
    assert_equal 'Edge 단위에 적용된 Material을 확인합니다.', checks.fetch('edge_material')[:description]
    assert_equal '재질 또는 Texture Mapping 경계 역할을 하는 coplanar Edge에 Soft가 적용되어 있는지 확인합니다.',
                 checks.fetch('soft_edge')[:description]
    assert_equal '동일한 재질과 동등한 Texture Mapping을 가진 coplanar Face 사이의 불필요한 Edge를 확인합니다.',
                 checks.fetch('unnecessary_edge')[:description]
    assert_empty checks.fetch('edge_material')[:items]
    assert_empty checks.fetch('soft_edge')[:items]
    assert_empty checks.fetch('unnecessary_edge')[:items]
  end

  def test_edge_rule_only_inspects_leaf_solid_groups
    solid_edge = entity('Edge', material: :edge)
    non_solid_edge = entity('Edge', material: :edge)
    parent_raw_edge = entity('Edge', material: :edge)

    solid_leaf = group('Solid Leaf', entities: [solid_edge], solid: true)
    non_solid_leaf = group('Non Solid Leaf', entities: [non_solid_edge])
    parent = group('Parent', entities: [parent_raw_edge, solid_leaf])
    root = group('Modeling', entities: [parent, non_solid_leaf])

    result = @inspector.inspect(root, [], ['edge'], 'modeling')
    rule = result[:rules].fetch(0)
    checks = rule[:checks].to_h { |check| [check[:id], check] }

    assert_equal 1, rule[:count]
    assert_equal 1, checks.fetch('edge_material')[:count]
    assert_equal 0, checks.fetch('soft_edge')[:count]
    assert_equal 0, checks.fetch('unnecessary_edge')[:count]
  end

  def test_edge_rule_inspects_each_solid_component_definition_only_once
    shared_edge = entity('Edge', material: :edge)
    shared_definition = FakeDefinition.new(
      name: 'Shared Solid Component',
      persistent_id: 950,
      entities: FakeEntities.new([shared_edge])
    )
    first = entity('ComponentInstance', definition: shared_definition, manifold: true)
    second = entity('ComponentInstance', definition: shared_definition, manifold: true)

    ignored_edge = entity('Edge', material: :edge)
    non_solid_definition = FakeDefinition.new(
      name: 'Non Solid Component',
      persistent_id: 951,
      entities: FakeEntities.new([ignored_edge])
    )
    non_solid = entity('ComponentInstance', definition: non_solid_definition, manifold: false)

    first_owner = group('First owner', entities: [first])
    second_owner = group('Second owner', entities: [second])
    ignored_owner = group('Ignored owner', entities: [non_solid])
    root = group('Modeling', entities: [first_owner, second_owner, ignored_owner])

    result = @inspector.inspect(root, [], ['edge'], 'modeling')
    rule = result[:rules].fetch(0)
    checks = rule[:checks].to_h { |check| [check[:id], check] }

    assert_equal 1, rule[:count]
    assert_equal 1, checks.fetch('edge_material')[:count]
    assert_equal 0, checks.fetch('soft_edge')[:count]
    assert_equal 0, checks.fetch('unnecessary_edge')[:count]
  end

  def test_shared_definition_edge_is_not_removed_when_instance_material_variants_disagree
    textured_material = FakeMaterial.new(texture: Object.new)
    faces = [
      FakeUVFace.new(nil, FakeNormal.new(1)) { |point| [point.x, point.y] },
      FakeUVFace.new(nil, FakeNormal.new(-1)) { |point| [point.x + 0.25, point.y] }
    ]
    edge = entity('Edge', softened: true, faces: faces)
    definition = FakeDefinition.new(
      name: 'Material Variant Definition',
      persistent_id: 954,
      entities: FakeEntities.new([edge])
    )
    plain = entity(
      'ComponentInstance',
      name: 'Plain',
      definition: definition,
      manifold: true,
      material: :plain
    )
    textured = entity(
      'ComponentInstance',
      name: 'Textured',
      definition: definition,
      manifold: true,
      material: textured_material
    )
    root = group('Modeling', entities: [plain, textured])

    inspection = @inspector.inspect(root, [], ['edge'])
    checks = inspection[:rules].first[:checks].to_h { |check| [check[:id], check] }
    changed_count = @inspector.disable_all_soft_edges(root)
    removed_count = @inspector.remove_all_unnecessary_edges(root)

    assert_equal 1, checks.fetch('soft_edge')[:count]
    assert_equal 0, checks.fetch('unnecessary_edge')[:count]
    assert_equal 1, changed_count
    assert_equal 0, removed_count
    assert edge.valid?
  end

  def test_component_definition_edge_fixes_run_once_for_shared_solid_definition
    material_boundary_faces = [
      entity('Face', material: :first, normal: FakeNormal.new(1)),
      entity('Face', material: :second, normal: FakeNormal.new(-1))
    ]
    unnecessary_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(-1))
    ]

    soft_edge = entity(
      'Edge',
      softened: true,
      smoothed: true,
      faces: material_boundary_faces
    )
    unnecessary_edge = entity('Edge', faces: unnecessary_faces)
    definition_entities = FakeEntities.new([soft_edge, unnecessary_edge])
    definition = FakeDefinition.new(
      name: 'Shared Solid Component',
      persistent_id: 952,
      entities: definition_entities
    )
    first = entity('ComponentInstance', definition: definition, manifold: true)
    second = entity('ComponentInstance', definition: definition, manifold: true)
    root = group('Modeling', entities: [first, second])

    changed_count = @inspector.disable_all_soft_edges(root)
    removed_count = @inspector.remove_all_unnecessary_edges(root)

    assert_equal 1, changed_count
    refute soft_edge.soft?
    assert soft_edge.smooth?
    assert_equal 1, removed_count
    refute unnecessary_edge.valid?
    assert_equal [[unnecessary_edge]], definition_entities.erase_batches
  end

  def test_edge_fixes_descend_into_solid_group_inside_shared_non_solid_component_definition
    material_boundary_faces = [
      entity('Face', material: :first, normal: FakeNormal.new(1)),
      entity('Face', material: :second, normal: FakeNormal.new(-1))
    ]
    unnecessary_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(-1))
    ]
    material_edge = entity('Edge', material: :edge)
    soft_edge = entity('Edge', softened: true, faces: material_boundary_faces)
    unnecessary_edge = entity('Edge', faces: unnecessary_faces)
    solid_group = group(
      'Nested Solid',
      entities: [material_edge, soft_edge, unnecessary_edge],
      solid: true
    )
    definition = FakeDefinition.new(
      name: 'Shared Non-Solid Assembly',
      persistent_id: 953,
      entities: FakeEntities.new([solid_group])
    )
    first = entity('ComponentInstance', definition: definition)
    second = entity('ComponentInstance', definition: definition)
    root = group('Modeling', entities: [first, second])

    inspection = @inspector.inspect(root, [], ['edge'])
    checks = inspection[:rules].first[:checks].to_h { |check| [check[:id], check] }
    changed_count = @inspector.disable_all_soft_edges(root)
    removed_count = @inspector.remove_all_unnecessary_edges(root)

    assert_equal 1, checks.fetch('edge_material')[:count]
    assert_equal 1, checks.fetch('soft_edge')[:count]
    assert_equal 1, checks.fetch('unnecessary_edge')[:count]
    assert_equal 1, changed_count
    refute soft_edge.soft?
    assert_equal 1, removed_count
    refute unnecessary_edge.valid?
    assert_equal [[unnecessary_edge]], solid_group.entities.erase_batches
  end

  def test_disable_all_soft_edges_only_updates_leaf_solid_groups
    material_boundary_faces = [
      entity('Face', material: :first, normal: FakeNormal.new(1)),
      entity('Face', material: :second, normal: FakeNormal.new(-1))
    ]
    unnecessary_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(-1))
    ]
    angled_faces = [
      entity('Face', normal: FakeNormal.new(1)),
      entity('Face', normal: FakeNormal.new(2))
    ]

    parent_raw_soft = entity(
      'Edge',
      softened: true,
      smoothed: true,
      faces: material_boundary_faces
    )
    solid_soft = entity(
      'Edge',
      softened: true,
      smoothed: false,
      faces: material_boundary_faces
    )
    non_solid_soft = entity(
      'Edge',
      softened: true,
      smoothed: true,
      faces: material_boundary_faces
    )
    unnecessary_soft = entity('Edge', softened: true, smoothed: true, faces: unnecessary_faces)
    angled_soft = entity('Edge', softened: true, smoothed: true, faces: angled_faces)

    solid_leaf = group(
      'Solid Leaf',
      entities: [solid_soft, unnecessary_soft, angled_soft],
      solid: true
    )
    non_solid_leaf = group('Non Solid Leaf', entities: [non_solid_soft])
    root = group('Modeling', entities: [parent_raw_soft, solid_leaf, non_solid_leaf])

    count = @inspector.disable_all_soft_edges(root)

    assert_equal 1, count
    assert parent_raw_soft.soft?
    refute solid_soft.soft?
    refute solid_soft.smooth?
    assert non_solid_soft.soft?
    assert unnecessary_soft.soft?
    assert unnecessary_soft.smooth?
    assert angled_soft.soft?
    assert angled_soft.smooth?
  end

  def test_rm_edge_rule_uses_the_same_three_edge_checks
    material_boundary_faces = [
      entity('Face', material: :first, normal: FakeNormal.new(1)),
      entity('Face', material: :second, normal: FakeNormal.new(-1))
    ]
    unnecessary_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(-1))
    ]
    material_edge = entity('Edge', material: :edge)
    soft_edge = entity('Edge', softened: true, smoothed: true, faces: material_boundary_faces)
    unnecessary_edge = entity('Edge', faces: unnecessary_faces)
    leaf = group(
      'Leaf',
      entities: [
        entity('Face', material: :front, back_material: :back),
        material_edge,
        soft_edge,
        unnecessary_edge
      ],
      solid: true
    )
    root = group('RM', entities: [leaf])

    result = @inspector.inspect(root, [], ['edge'], 'rm')
    rule = result[:rules].first
    checks = rule[:checks].to_h { |check| [check[:id], check] }

    assert_equal 'edge', rule[:id]
    assert_equal 3, rule[:count]
    assert_equal 1, checks.fetch('edge_material')[:count]
    assert_equal 1, checks.fetch('soft_edge')[:count]
    assert_equal 1, checks.fetch('unnecessary_edge')[:count]
    assert_equal SeoulSpaceVerify::ModelingInspector::EDGE_CHECK_DEFINITIONS.keys.map(&:to_s), checks.keys
  end

  def test_remove_all_unnecessary_edges_only_erases_leaf_solid_candidates
    unnecessary_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(-1))
    ]
    boundary_faces = [
      entity('Face', material: :first, normal: FakeNormal.new(1)),
      entity('Face', material: :second, normal: FakeNormal.new(-1))
    ]
    angled_faces = [
      entity('Face', material: :same, normal: FakeNormal.new(1)),
      entity('Face', material: :same, normal: FakeNormal.new(2))
    ]
    textured_material = FakeMaterial.new(texture: Object.new)
    uv_boundary_faces = [
      FakeUVFace.new(textured_material, FakeNormal.new(1)) { |point| [point.x, point.y] },
      FakeUVFace.new(textured_material, FakeNormal.new(-1)) { |point| [point.x + 0.25, point.y] }
    ]

    parent_raw_unnecessary = entity('Edge', faces: unnecessary_faces)
    solid_unnecessary = entity('Edge', faces: unnecessary_faces)
    non_solid_unnecessary = entity('Edge', faces: unnecessary_faces)
    material_boundary = entity('Edge', faces: boundary_faces)
    uv_boundary = entity('Edge', faces: uv_boundary_faces)
    outer_edge = entity('Edge', faces: [unnecessary_faces.first])
    non_coplanar = entity('Edge', faces: angled_faces)

    solid_leaf = group(
      'Solid Leaf',
      entities: [
        solid_unnecessary,
        material_boundary,
        uv_boundary,
        outer_edge,
        non_coplanar
      ],
      solid: true
    )
    non_solid_leaf = group('Non Solid Leaf', entities: [non_solid_unnecessary])
    root = group(
      'Modeling',
      entities: [parent_raw_unnecessary, solid_leaf, non_solid_leaf]
    )

    count = @inspector.remove_all_unnecessary_edges(root)

    assert_equal 1, count
    assert parent_raw_unnecessary.valid?
    refute solid_unnecessary.valid?
    assert non_solid_unnecessary.valid?
    assert material_boundary.valid?
    assert uv_boundary.valid?
    assert outer_edge.valid?
    assert non_coplanar.valid?
    assert_empty root.entities.erase_batches
    assert_equal [[solid_unnecessary]], solid_leaf.entities.erase_batches
    assert_empty non_solid_leaf.entities.erase_batches
  end

  def test_incremental_inspection_advances_once_per_solid_for_reversed_faces
    inspected_groups = []
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) do |group|
      inspected_groups << group
      []
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_inspector)
    solid_a = group('Solid A', entities: [entity('Face', material: :front)], solid: true)
    solid_b = group('Solid B', entities: [entity('Face', material: :front)], solid: true)
    non_solid = group('Open', entities: [entity('Face', material: :front)], solid: false)
    root = group('Modeling', entities: [solid_a, solid_b, non_solid])

    session = inspector.begin_inspection(root)
    events = []
    events << session.advance until session.complete?

    assert_equal 2, session.solid_count
    assert_equal 7, session.total_steps
    assert_equal [1, 2, 3, 4, 5, 6, 7], events.map { |event| event[:current] }
    assert_equal %w[solid_leaf material edge tag reversed_face reversed_face solid_overlap],
                 events.map { |event| event[:rule_id] }
    assert_equal [1, 1, 1, 1, 1, 2, 1], events.map { |event| event[:rule_current] }
    assert_equal [1, 1, 1, 1, 2, 2, 1], events.map { |event| event[:rule_total] }
    assert_equal [
      'solid_leaf',
      'material',
      'edge',
      'tag',
      nil,
      'reversed_face',
      'solid_overlap'
    ], events.map { |event| event[:rule]&.fetch(:id) }
    assert_equal [solid_a, solid_b], inspected_groups
    assert events.last[:completed]
    assert_equal 4, events.last[:inspection][:issue_count]
  end

  def test_rm_inspection_steps_follow_the_rm_card_order
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) { |_group| [] }
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) { |_contexts| [] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_inspector,
      overlap_inspector,
      -> { format_only_tag_catalog }
    )
    leaf = group('RM Solid', entities: [entity('Face')], solid: true)
    root = group('RM', entities: [leaf])
    rule_ids = %w[solid_leaf material edge tag door_contact reversed_face solid_overlap]

    session = inspector.begin_inspection(root, [], rule_ids, 'rm')
    events = []
    events << session.advance until session.complete?

    assert_equal %w[solid_leaf material edge tag door_contact reversed_face solid_overlap],
                 events.map { |event| event[:rule_id] }
    assert_equal rule_ids, events.last[:inspection][:rules].map { |rule| rule[:id] }
  end

  def test_solid_overlap_pair_is_reported
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) { |_group| [] }
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |contexts|
      solids = contexts.select { |context| context[:leaf] && context[:solid] }
      [[solids[0], solids[1]]]
    end
    overlap_inspector.define_singleton_method(:inspect_pair) do |_first, _second, _entities, _parent_transform|
      {
        ok: true,
        overlap: true,
        volume_mm3: 125.5,
        overlay_geometry: { triangles: [:triangle], lines: [:line] }
      }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_inspector,
      overlap_inspector
    )
    first = group('First', entities: [entity('Face', material: :front)], solid: true)
    second = group('Second', entities: [entity('Face', material: :front)], solid: true)
    root = group('Modeling', entities: [first, second])

    result = inspector.inspect(root)
    rule = result[:rules].find { |candidate| candidate[:id] == 'solid_overlap' }

    assert_equal 1, rule[:count]
    assert_equal 'solid_overlap', rule[:items].first[:code]
    assert_equal "#{first.persistent_id}, #{second.persistent_id}", rule[:items].first[:entity_id]
    assert_includes rule[:items].first[:message], '125.500 mm³'
    assert_equal [
      [root, first].map(&:persistent_id).join('.'),
      [root, second].map(&:persistent_id).join('.')
    ], rule[:items].first[:focus_pid_paths]
    assert_equal(
      { triangles: [:triangle], lines: [:line] },
      inspector.overlap_geometry([
        [root, second].map(&:persistent_id).join('.'),
        [root, first].map(&:persistent_id).join('.')
      ])
    )
  end

  def test_overlap_workspace_session_is_opened_once_and_closed_after_last_pair
    calls = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |contexts|
      solids = contexts.select { |context| context[:leaf] && context[:solid] }
      [[solids[0], solids[1]]]
    end
    overlap_inspector.define_singleton_method(:begin_session) do |contexts, target_entities|
      calls << [:begin, contexts.map { |context| context[:group] }, target_entities]
    end
    overlap_inspector.define_singleton_method(:inspect_pair) do |first, second, _entities, _transform|
      calls << [:inspect, first[:group], second[:group]]
      { ok: true, overlap: false, volume_mm3: 0.0 }
    end
    overlap_inspector.define_singleton_method(:end_session) { calls << [:end] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new, overlap_inspector)
    first = group('First', entities: [entity('Face')], solid: true)
    second = group('Second', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, second])

    session = inspector.begin_inspection(root, [], ['solid_overlap'])
    event = session.advance

    assert event[:completed]
    assert_equal :begin, calls[0][0]
    assert_equal [first, second], calls[0][1]
    assert_equal [:inspect, first, second], calls[1]
    assert_equal [:end], calls[2]
  end

  def test_cancelling_overlap_inspection_closes_workspace_session
    calls = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |contexts|
      solids = contexts.select { |context| context[:leaf] && context[:solid] }
      [[solids[0], solids[1]], [solids[0], solids[2]]]
    end
    overlap_inspector.define_singleton_method(:begin_session) do |_contexts, _target_entities|
      calls << :begin
    end
    overlap_inspector.define_singleton_method(:inspect_pair) do |_first, _second, _entities, _transform|
      calls << :inspect
      { ok: true, overlap: false, volume_mm3: 0.0 }
    end
    overlap_inspector.define_singleton_method(:end_session) { calls << :end }
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new, overlap_inspector)
    solids = 3.times.map do |index|
      group("Solid #{index}", entities: [entity('Face')], solid: true)
    end
    root = group('Modeling', entities: solids)

    session = inspector.begin_inspection(root, [], ['solid_overlap'])
    session.advance
    cancelled = session.cancel

    assert_equal %i[begin inspect end], calls
    assert cancelled[:cancelled]
    assert_equal 1, cancelled[:current]
    assert_equal 2, cancelled[:total]
    assert cancelled[:inspection][:cancelled]
    refute cancelled[:inspection][:passed]
    assert_equal 'cancelled', cancelled[:inspection][:rules].first[:status]
  end

  def test_solid_component_instance_is_allowed_for_modeling_and_rm
    component = entity('ComponentInstance', name: 'Window', manifold: true)
    leaf = group('Leaf', entities: [component])
    root = group('Modeling', entities: [leaf])

    %w[modeling rm].each do |inspection_type|
      result = @inspector.inspect(root, [], ['solid_leaf'], inspection_type)
      rule = result[:rules].first

      assert result[:passed]
      assert_equal 0, result[:issue_count]
      assert_equal 0, result[:error_count]
      assert_equal 0, result[:warning_count]
      assert_equal 0, rule[:error_count]
      assert_equal 0, rule[:warning_count]
    end
  end

  def test_non_solid_component_instance_is_reported_as_non_solid_terminal_entity
    component = entity('ComponentInstance', name: 'Window')
    owner = group('Owner', entities: [component])
    root = group('Modeling', entities: [owner])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    check = result[:rules].first[:checks].find { |item| item[:id] == 'non_solid_leaf' }
    issue = check[:items].first

    refute result[:passed]
    assert_equal 1, result[:issue_count]
    assert_equal component.persistent_id, issue[:entity_id]
    assert_equal 'Modeling / Owner / Window', issue[:path]
    assert_equal [root, owner, component].map(&:persistent_id).join('.'),
                 issue[:focus_pid_path]
    assert_equal '말단 Entity가 Solid가 아닙니다.', issue[:message]
  end

  def test_solid_group_and_solid_component_instance_are_both_allowed_as_terminals
    solid_group = group('Wall', entities: [entity('Face')], solid: true)
    solid_component = entity('ComponentInstance', name: 'Window', manifold: true)
    root = group('Modeling', entities: [solid_group, solid_component])

    result = @inspector.inspect(root, [], ['solid_leaf'])

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_non_solid_component_descends_to_solid_group_in_its_definition
    solid_group = group('Window Solid', entities: [entity('Face')], solid: true)
    definition = FakeDefinition.new(
      name: 'Window Assembly Definition',
      persistent_id: 904,
      entities: FakeEntities.new([solid_group])
    )
    component = entity('ComponentInstance', name: 'Window Assembly', definition: definition)
    root = group('Modeling', entities: [component])

    result = @inspector.inspect(root, [], ['solid_leaf'])

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_non_solid_component_definition_is_checked_only_once_across_instances
    definition = FakeDefinition.new(
      name: 'Open Component Definition',
      persistent_id: 908,
      entities: FakeEntities.new
    )
    first = entity('ComponentInstance', name: 'First Placement', definition: definition)
    second = entity('ComponentInstance', name: 'Second Placement', definition: definition)
    root = group('Modeling', entities: [first, second])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    check = result[:rules].first[:checks].find { |item| item[:id] == 'non_solid_leaf' }

    assert_equal 1, result[:issue_count]
    assert_equal [first.persistent_id], check[:entity_ids]
    assert_equal ['Modeling / First Placement'], check[:items].map { |item| item[:path] }
  end

  def test_shared_non_solid_component_definition_descendants_are_checked_once
    broken_group = group('Broken Solid', entities: [entity('Face')])
    definition = FakeDefinition.new(
      name: 'Shared Assembly Definition',
      persistent_id: 909,
      entities: FakeEntities.new([broken_group])
    )
    first = entity('ComponentInstance', name: 'First Assembly', definition: definition)
    second = entity('ComponentInstance', name: 'Second Assembly', definition: definition)
    root = group('Modeling', entities: [first, second])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    check = result[:rules].first[:checks].find { |item| item[:id] == 'non_solid_leaf' }

    assert_equal 1, result[:issue_count]
    assert_equal 1, check[:items].length
    assert_equal 'Modeling / First Assembly / Broken Solid', check[:items].first[:path]
  end

  def test_different_non_solid_component_definitions_are_each_checked
    first_definition = FakeDefinition.new(
      name: 'First Definition',
      persistent_id: 910,
      entities: FakeEntities.new
    )
    second_definition = FakeDefinition.new(
      name: 'Second Definition',
      persistent_id: 911,
      entities: FakeEntities.new
    )
    first = entity('ComponentInstance', name: 'First', definition: first_definition)
    second = entity('ComponentInstance', name: 'Second', definition: second_definition)
    root = group('Modeling', entities: [first, second])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    check = result[:rules].first[:checks].find { |item| item[:id] == 'non_solid_leaf' }

    assert_equal 2, result[:issue_count]
    assert_equal [first.persistent_id, second.persistent_id], check[:entity_ids]
  end

  def test_solid_overlap_keeps_every_instance_of_a_shared_component_definition
    definition = FakeDefinition.new(
      name: 'Shared Solid Definition',
      persistent_id: 912,
      entities: FakeEntities.new([entity('Face')])
    )
    first = entity('ComponentInstance', name: 'First Solid', definition: definition, manifold: true)
    second = entity('ComponentInstance', name: 'Second Solid', definition: definition, manifold: true)
    root = group('Modeling', entities: [first, second])
    candidates = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |contexts|
      candidates.concat(contexts.select { |context| context[:leaf] && context[:solid] })
      []
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new, overlap_inspector)

    inspector.begin_inspection(root, [], ['solid_overlap'])

    assert_equal [first, second], candidates.map { |context| context[:group] }
  end

  def test_non_solid_component_reports_only_its_non_solid_terminal_group
    broken_group = group('Broken Solid', entities: [entity('Face')])
    definition = FakeDefinition.new(
      name: 'Window Assembly Definition',
      persistent_id: 905,
      entities: FakeEntities.new([broken_group])
    )
    component = entity('ComponentInstance', name: 'Window Assembly', definition: definition)
    root = group('Modeling', entities: [component])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    check = result[:rules].first[:checks].find { |item| item[:id] == 'non_solid_leaf' }
    issue = check[:items].first

    assert_equal 1, result[:issue_count]
    assert_equal broken_group.persistent_id, issue[:entity_id]
    assert_equal 'Modeling / Window Assembly / Broken Solid', issue[:path]
    assert_equal [root, component, broken_group].map(&:persistent_id).join('.'),
                 issue[:focus_pid_path]
  end

  def test_non_solid_component_reports_raw_geometry_next_to_nested_group
    raw_face = entity('Face')
    solid_group = group('Window Solid', entities: [entity('Face')], solid: true)
    definition = FakeDefinition.new(
      name: 'Window Assembly Definition',
      persistent_id: 906,
      entities: FakeEntities.new([raw_face, solid_group])
    )
    component = entity('ComponentInstance', name: 'Window Assembly', definition: definition)
    root = group('Modeling', entities: [component])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    check = result[:rules].first[:checks].find { |item| item[:id] == 'raw_geometry' }
    issue = check[:items].first

    assert_equal 1, result[:issue_count]
    assert_equal component.persistent_id, issue[:entity_id]
    assert_equal [raw_face.persistent_id], issue[:entity_ids]
    assert_equal 'Modeling / Window Assembly', issue[:path]
  end

  def test_solid_component_does_not_descend_into_its_definition
    nested_non_solid_group = group('Internal Group', entities: [entity('Face')])
    definition = FakeDefinition.new(
      name: 'Solid Component Definition',
      persistent_id: 907,
      entities: FakeEntities.new([nested_non_solid_group])
    )
    component = entity(
      'ComponentInstance',
      name: 'Solid Component',
      definition: definition,
      manifold: true
    )
    root = group('Modeling', entities: [component])

    result = @inspector.inspect(root, [], ['solid_leaf'])

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_visible_overlap_scope_excludes_hidden_solids_and_hidden_ancestors
    candidates = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |contexts|
      candidates.concat(contexts.select { |context| context[:leaf] && context[:solid] })
      []
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new, overlap_inspector)
    visible = group('Visible', entities: [entity('Face')], solid: true)
    hidden = group('Hidden', entities: [entity('Face')], solid: true, hidden: true)
    tagged_off = group(
      'Tag off',
      entities: [entity('Face')],
      solid: true,
      layer: FakeLayer.new(false)
    )
    nested = group('Nested', entities: [entity('Face')], solid: true)
    hidden_parent = group('Hidden parent', entities: [nested], hidden: true)
    root = group('Modeling', entities: [visible, hidden, tagged_off, hidden_parent])

    inspector.begin_inspection(root, [], ['solid_overlap'], 'modeling', 'visible')

    assert_equal [visible], candidates.map { |context| context[:group] }
  end

  def test_rm_modeling_overlap_runs_in_requested_rm_category_order_and_inherits_tags
    calls = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_cross_pairs) do |first, second|
      calls << [:candidates, first.map { |item| item[:effective_tag_name] }]
      first.product(second)
    end
    overlap_inspector.define_singleton_method(:begin_session) do |contexts, _target_entities|
      calls << [:begin, contexts.map { |item| item[:effective_tag_name] }]
    end
    overlap_inspector.define_singleton_method(:inspect_pair) do |first, second, _entities, _transform|
      calls << [:inspect, first[:effective_tag_name], second[:effective_tag_name]]
      overlap = first[:effective_tag_name] == 'F01F01_RM_DR'
      {
        ok: true,
        overlap: overlap,
        volume_mm3: overlap ? 12.5 : 0.0,
        overlay_geometry: overlap ? { triangles: [:triangle], lines: [:line] } : nil
      }
    end
    overlap_inspector.define_singleton_method(:release_contexts) do |contexts|
      calls << [:release, contexts.map { |item| item[:effective_tag_name] }.uniq]
    end
    overlap_inspector.define_singleton_method(:end_session) { calls << [:end] }

    catalog = Object.new
    catalog.define_singleton_method(:normalize_building_type) { |value| value.to_s }
    catalog.define_singleton_method(:rm_kind) do |tag, building_type:|
      raise 'wrong building' unless building_type == 'subway'
      {
        'F01F01_IP_RM_23' => :other,
        'F01F01_RM_DR' => :door,
        'F01F01_RM_WD' => :window,
        'F01F02_IP_RM_05' => :stair
      }[tag]
    end
    catalog.define_singleton_method(:modeling_kind) do |tag, building_type:|
      :structure if building_type == 'subway' && tag == 'F01F01_IS_WL'
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      Object.new,
      overlap_inspector,
      -> { catalog }
    )
    rm_children = [
      tagged_leaf_container('기타공간 RM', 'F01F01_IP_RM_23'),
      tagged_leaf_container('문 RM', 'F01F01_RM_DR'),
      tagged_leaf_container('창문 RM', 'F01F01_RM_WD'),
      tagged_leaf_container('계단 RM', 'F01F02_IP_RM_05')
    ]
    modeling = group(
      'Modeling',
      entities: [tagged_leaf_container('벽', 'F01F01_IS_WL')]
    )
    rm = group('RM', entities: rm_children)

    session = inspector.begin_inspection(
      rm,
      [],
      ['rm_modeling_overlap'],
      'rm',
      'all',
      modeling,
      [],
      'subway'
    )
    events = []
    events << session.advance until session.complete?

    assert_equal 4, session.rm_modeling_overlap_pair_count
    assert_equal [
      '기타공간 RM 검사 1 / 1 Pair',
      '문 RM 검사 1 / 1 Pair',
      '창문 RM 검사 1 / 1 Pair',
      '계단 RM 검사 1 / 1 Pair'
    ], events.map { |event| event[:label] }
    assert_equal %w[
      F01F01_IP_RM_23 F01F01_RM_DR F01F01_RM_WD F01F02_IP_RM_05
    ], calls.select { |call| call[0] == :inspect }.map { |call| call[1] }
    assert_equal 4, calls.count { |call| call[0] == :release }
    assert_equal :end, calls.last.first
    rule = events.last[:inspection][:rules].first
    assert_equal 'rm_modeling_overlap', rule[:id]
    assert_equal 1, rule[:count]
    assert_equal 'rm_modeling_overlap_error', rule[:items].first[:code]
    assert_equal %w[error warning], rule[:severity_groups].map { |group| group[:severity] }
    assert_equal [1, 0], rule[:severity_groups].map { |group| group[:count] }
    assert_includes rule[:items].first[:message], '문 RM'
  end

  def test_rm_modeling_overlap_classifies_normal_error_and_warning_pairs
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_cross_pairs) { |first, second| first.product(second) }
    overlap_inspector.define_singleton_method(:begin_session) { |_contexts, _entities| true }
    overlap_inspector.define_singleton_method(:inspect_pair) do |_first, _second, _entities, _transform|
      { ok: true, overlap: true, volume_mm3: 5.0 }
    end
    overlap_inspector.define_singleton_method(:release_contexts) { |_contexts| true }
    overlap_inspector.define_singleton_method(:end_session) { true }

    catalog = Object.new
    catalog.define_singleton_method(:normalize_building_type) { |_value| 'subway' }
    catalog.define_singleton_method(:rm_kind) do |tag, building_type:|
      raise 'wrong building' unless building_type == 'subway'
      {
        'F01F01_IP_RM_23' => :other,
        'F01F01_RM_DR' => :door,
        'F01F01_RM_WD' => :window
      }[tag]
    end
    catalog.define_singleton_method(:modeling_kind) do |tag, building_type:|
      raise 'wrong building' unless building_type == 'subway'
      {
        'F01F01_IS_WL' => :structure,
        'F01F01_IS_DR' => :door,
        'F01F01_IS_WD' => :window
      }[tag]
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      Object.new,
      overlap_inspector,
      -> { catalog }
    )
    rm = group('RM', entities: [
      tagged_leaf_container('기타공간 RM', 'F01F01_IP_RM_23'),
      tagged_leaf_container('문 RM', 'F01F01_RM_DR'),
      tagged_leaf_container('창문 RM', 'F01F01_RM_WD')
    ])
    modeling = group('Modeling', entities: [
      tagged_leaf_container('구조 벽', 'F01F01_IS_WL'),
      tagged_leaf_container('구조 문', 'F01F01_IS_DR'),
      tagged_leaf_container('구조 창문', 'F01F01_IS_WD')
    ])

    session = inspector.begin_inspection(
      rm, [], ['rm_modeling_overlap'], 'rm', 'all', modeling, [], 'subway'
    )
    event = session.advance until session.complete?
    result = event[:inspection]
    rule = result[:rules].first

    assert_equal 9, session.rm_modeling_overlap_pair_count
    assert_equal 7, rule[:count]
    assert_equal [6, 1], rule[:severity_groups].map { |group| group[:count] }
    assert_equal 6, result[:error_count]
    assert_equal 1, result[:warning_count]
    refute result[:passed]
    refute rule[:items].any? { |item| item[:message].start_with?('문 RM Solid가 구조/문 ') }
    refute rule[:items].any? { |item| item[:message].start_with?('창문 RM Solid가 구조/창문 ') }
  end

  def test_other_and_stair_rm_with_structural_window_are_warning_only
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_cross_pairs) { |first, second| first.product(second) }
    overlap_inspector.define_singleton_method(:begin_session) { |_contexts, _entities| true }
    overlap_inspector.define_singleton_method(:inspect_pair) do |_first, _second, _entities, _transform|
      { ok: true, overlap: true, volume_mm3: 2.0 }
    end
    overlap_inspector.define_singleton_method(:release_contexts) { |_contexts| true }
    overlap_inspector.define_singleton_method(:end_session) { true }
    catalog = Object.new
    catalog.define_singleton_method(:normalize_building_type) { |_value| 'subway' }
    catalog.define_singleton_method(:rm_kind) do |tag, building_type:|
      next unless building_type == 'subway'

      {
        'F01F01_IP_RM_23' => :other,
        'F01F02_IP_RM_05' => :stair
      }[tag]
    end
    catalog.define_singleton_method(:modeling_kind) { |_tag, building_type:| building_type == 'subway' ? :window : nil }
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new, overlap_inspector, -> { catalog })
    rm = group('RM', entities: [
      tagged_leaf_container('기타공간 RM', 'F01F01_IP_RM_23'),
      tagged_leaf_container('계단 RM', 'F01F02_IP_RM_05')
    ])
    modeling = group('Modeling', entities: [tagged_leaf_container('구조 창문', 'F01F01_IS_WD')])

    session = inspector.begin_inspection(
      rm, [], ['rm_modeling_overlap'], 'rm', 'all', modeling, [], 'subway'
    )
    event = session.advance until session.complete?
    result = event[:inspection]

    assert result[:passed]
    assert_equal 0, result[:error_count]
    assert_equal 2, result[:warning_count]
    assert result[:rules].first[:items].all? { |item| item[:code] == 'rm_modeling_overlap_warning' }
    assert result[:rules].first[:items].any? { |item| item[:message].start_with?('계단 RM Solid가 구조/창문 ') }
  end

  def test_only_selected_rules_are_run_and_returned
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) do |_group|
      raise 'Reversed Face should not run'
    end
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |_contexts|
      raise 'Overlap candidate scan should not run'
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_inspector,
      overlap_inspector
    )
    leaf = group('Leaf', entities: [entity('Face', material: :front)], solid: true)
    root = group('Modeling', entities: [leaf])

    session = inspector.begin_inspection(root, [], ['solid_leaf'])
    event = session.advance

    assert session.complete?
    assert_equal 1, session.total_steps
    assert_equal 'solid_leaf', event[:rule][:id]
    assert_equal ['solid_leaf'], event[:inspection][:rules].map { |rule| rule[:id] }
  end

  def test_native_orientation_is_the_default_and_reuses_existing_issue_path
    reversed_face = entity('Face', material: :front)
    leaf = group('Leaf', entities: [reversed_face], solid: true)
    root = group('Modeling', entities: [leaf])
    ruby_inspector = Object.new
    ruby_inspector.define_singleton_method(:reversed_faces) { |_group| raise 'Ruby fallback should not run' }
    bridge = FakeOrientationNativeBridge.new do |contexts|
      { contexts.first[:persistent_id_path] => [reversed_face.persistent_id] }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      ruby_inspector,
      orientation_native_bridge: bridge
    )

    result = inspector.inspect(root, [], ['reversed_face'])
    rule = result[:rules].first

    assert bridge.started
    assert_equal 1, bridge.contexts.length
    assert_equal 1, rule[:count]
    assert_equal [reversed_face.persistent_id], rule[:items].first[:entity_ids]
  end

  def test_native_orientation_progress_is_polled_in_solid_units
    face = entity('Face')
    leaf = group('Leaf', entities: [face], solid: true)
    root = group('Modeling', entities: [leaf])
    bridge = FakeOrientationNativeBridge.new(
      progresses: [
        { current: 0, total: 1, running: true, completed: false },
        { current: 1, total: 1, running: false, completed: true, worker_count: 1, elapsed_ms: 1 }
      ]
    ) { |contexts| { contexts.first[:persistent_id_path] => [] } }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      Object.new,
      orientation_native_bridge: bridge
    )
    session = inspector.begin_inspection(root, [], ['reversed_face'])

    pending = session.advance
    completed = session.advance

    refute pending[:completed]
    assert_equal [0, 1], [pending[:rule_current], pending[:rule_total]]
    assert completed[:completed]
    assert_equal 'completed', completed[:inspection][:rules].first[:status]
  end

  def test_native_orientation_unavailable_uses_ruby_fallback
    face = entity('Face')
    leaf = group('Leaf', entities: [face], solid: true)
    root = group('Modeling', entities: [leaf])
    inspected = []
    ruby_inspector = Object.new
    ruby_inspector.define_singleton_method(:reversed_faces) do |group|
      inspected << group
      [face]
    end
    bridge = FakeOrientationNativeBridge.new(available: false)
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      ruby_inspector,
      orientation_native_bridge: bridge
    )

    result = inspector.inspect(root, [], ['reversed_face'])

    assert_equal [leaf], inspected
    assert_equal [face.persistent_id], result[:rules].first[:items].first[:entity_ids]
    refute bridge.started
  end

  def test_missing_native_solid_result_falls_back_only_for_that_solid
    first_face = entity('Face')
    second_face = entity('Face')
    first = group('First', entities: [first_face], solid: true)
    second = group('Second', entities: [second_face], solid: true)
    root = group('Modeling', entities: [first, second])
    fallback_groups = []
    ruby_inspector = Object.new
    ruby_inspector.define_singleton_method(:reversed_faces) do |group|
      fallback_groups << group
      group == second ? [second_face] : []
    end
    bridge = FakeOrientationNativeBridge.new do |contexts|
      { contexts.first[:persistent_id_path] => [] }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      ruby_inspector,
      orientation_native_bridge: bridge
    )

    result = inspector.inspect(root, [], ['reversed_face'])

    assert_equal [second], fallback_groups
    assert_equal [second_face.persistent_id], result[:rules].first[:items].first[:entity_ids]
  end

  def test_native_orientation_checks_a_mirrored_shared_definition_once_without_transform
    face = entity('Face')
    definition = FakeDefinition.new(
      name: 'Shared Native Definition',
      persistent_id: 945,
      entities: FakeEntities.new([face])
    )
    first = entity('ComponentInstance', name: 'First', definition: definition, manifold: true)
    mirrored = entity('ComponentInstance', name: 'Mirrored', definition: definition, manifold: true)
    mirrored.define_singleton_method(:transformation) { :mirrored_transform }
    root = group('Modeling', entities: [first, mirrored])
    ruby_inspector = Object.new
    ruby_inspector.define_singleton_method(:reversed_faces) { |_group| raise 'Ruby fallback should not run' }
    bridge = FakeOrientationNativeBridge.new do |contexts|
      { contexts.first[:persistent_id_path] => [] }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      ruby_inspector,
      orientation_native_bridge: bridge
    )

    result = inspector.inspect(root, [], ['reversed_face'])

    assert_equal [first], bridge.contexts.map { |context| context[:group] }
    assert_equal 0, result[:rules].first[:count]
  end

  def test_cancelling_native_orientation_clears_workers_and_session
    face = entity('Face')
    leaf = group('Leaf', entities: [face], solid: true)
    root = group('Modeling', entities: [leaf])
    bridge = FakeOrientationNativeBridge.new(
      progresses: [{ current: 0, total: 1, running: true, completed: false }]
    )
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      Object.new,
      orientation_native_bridge: bridge
    )
    session = inspector.begin_inspection(root, [], ['reversed_face'])
    session.advance

    cancelled = session.cancel

    assert cancelled[:cancelled]
    assert_operator bridge.clear_count, :>=, 2
  end

  def test_native_overlap_weight_does_not_prevent_session_completion
    solids = Array.new(317) do |index|
      group("Solid #{index}", entities: [entity('Face')], solid: true)
    end
    root = group('Modeling', entities: solids)
    session = @inspector.begin_inspection(root, [], %w[solid_leaf material solid_overlap])

    events = 3.times.map { session.advance }

    assert_equal 50_088, session.total_steps
    assert_equal [1, 2, 50_088], events.map { |event| event[:current] }
    refute events[0][:completed]
    refute events[1][:completed]
    assert events[2][:completed]
    assert events[2][:inspection]
    assert session.complete?
  end

  def test_door_contact_warns_unless_door_touches_exactly_two_non_door_window_rooms
    counts = { 'Door 정상' => 2, 'Door 확인' => 1 }
    door_inspector = Object.new
    door_inspector.define_singleton_method(:prepare) do |contexts, catalog:, building_type:|
      raise 'catalog missing' unless catalog
      raise 'wrong building type' unless building_type == 'public'

      contexts.filter_map do |context|
        name = context[:group].name
        { context: context, contact_count: counts.fetch(name) } if counts.key?(name)
      end
    end
    door_inspector.define_singleton_method(:adjacent_count) { |entry| entry[:contact_count] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::FaceOrientationInspector.new,
      SeoulSpaceVerify::SolidOverlapInspector.new,
      -> { format_only_tag_catalog },
      door_inspector
    )
    valid_door = group(
      'Door 정상',
      entities: [entity('Face')],
      solid: true,
      layer: FakeLayer.new(true, 'F01F01_RM_DR')
    )
    invalid_door = group(
      'Door 확인',
      entities: [entity('Face')],
      solid: true,
      layer: FakeLayer.new(true, 'F01F01_RM_DR')
    )
    root = group('RM', entities: [valid_door, invalid_door])

    result = inspector.inspect(root, [], ['door_contact'], 'rm', 'all', nil, [], 'public')
    rule = result[:rules].fetch(0)
    check = rule[:checks].fetch(0)

    assert result[:passed]
    assert_equal 1, result[:issue_count]
    assert_equal 1, result[:warning_count]
    assert_equal 0, result[:error_count]
    assert_equal 'door_contact', rule[:id]
    assert_equal 'warning', check[:severity]
    assert_equal 'door_contact_count', check[:items].first[:code]
    assert_equal 'Door(Door 확인)가 RM 1개와 접하고 있습니다.', check[:items].first[:message]
    assert_equal invalid_door.persistent_id, check[:items].first[:entity_id]
  end

  def test_native_overlap_is_polled_and_geometry_is_loaded_only_when_requested
    calls = []
    progress_calls = 0
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      modeling_solids = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      rm_solids = rm_contexts.select { |context| context[:leaf] && context[:solid] }
      calls << [:load, modeling_solids.length, rm_solids.length]
      @test_overlap_key = modeling_solids.map { |context| context[:persistent_id_path] }.sort.join(':')
      { modeling: modeling_solids.length, rm: rm_solids.length }
    end
    overlap_inspector.define_singleton_method(:start_check) { |type| calls << [:start, type] }
    overlap_inspector.define_singleton_method(:progress) do
      progress_calls += 1
      if progress_calls == 1
        { current: 0, total: 1, running: true, completed: false }
      else
        { current: 1, total: 1, running: false, completed: true, overlap_keys: [@test_overlap_key] }
      end
    end
    overlap_inspector.define_singleton_method(:release_solid_pools) do
      calls << [:release]
      true
    end
    overlap_inspector.define_singleton_method(:overlap_geometry) do |type, key|
      calls << [:geometry, type, key]
      { triangles: [:native_triangle], lines: [] }
    end
    overlap_inspector.define_singleton_method(:clear_session) { calls << [:clear] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new, overlap_inspector)
    first = group('First', entities: [entity('Face')], solid: true)
    second = group('Second', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, second])

    session = inspector.begin_inspection(root, [], ['solid_overlap'])
    pending = session.advance
    completed = session.advance
    paths = completed[:inspection][:rules].first[:items].first[:focus_pid_paths]

    refute pending[:completed]
    assert completed[:completed]
    assert_equal 1, completed[:inspection][:rules].first[:count]
    assert_equal [[:load, 2, 0], [:start, 'modeling'], [:release]], calls
    assert_equal({ triangles: [:native_triangle], lines: [] }, inspector.overlap_geometry(paths.reverse))
    assert_equal :geometry, calls.last.first
  end

  private

  def format_only_tag_catalog
    SeoulSpaceVerify::RmModelingTagCatalog.new([], source: :fallback)
  end

  def inspector_with_tag_catalog(catalog)
    SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::FaceOrientationInspector.new,
      SeoulSpaceVerify::SolidOverlapInspector.new,
      -> { catalog }
    )
  end

  def all_issue_codes(result)
    result[:rules].flat_map do |rule|
      ([rule] + Array(rule[:checks])).flat_map do |container|
        container[:items].map { |item| item[:code] }
      end
    end
  end

  def group(
    name,
    entities:,
    solid: false,
    material: nil,
    hidden: false,
    layer: nil,
    softened: false,
    smoothed: false,
    faces: nil,
    normal: nil
  )
    entity(
      'Group',
      name: name,
      entities: entities,
      manifold: solid,
      material: material,
      hidden: hidden,
      layer: layer,
      softened: softened,
      smoothed: smoothed,
      faces: faces,
      normal: normal
    )
  end

  def tagged_leaf_container(name, tag_name)
    leaf = group("#{name} Solid", entities: [entity('Face')], solid: true)
    group(name, entities: [leaf], layer: FakeLayer.new(true, tag_name))
  end

  def entity(
    type,
    name: '',
    material: nil,
    back_material: nil,
    entities: nil,
    manifold: false,
    hidden: false,
    layer: nil,
    softened: false,
    smoothed: false,
    faces: nil,
    normal: nil,
    definition: nil
  )
    @next_id += 1
    FakeEntity.new(
      typename: type,
      name: name,
      persistent_id: @next_id,
      material: material,
      back_material: back_material,
      entities: type == 'Group' && !entities.nil? ? FakeEntities.new(entities) : entities,
      manifold: manifold,
      hidden: hidden,
      layer: layer,
      softened: softened,
      smoothed: smoothed,
      faces: faces,
      normal: normal,
      definition: definition
    )
  end
end
