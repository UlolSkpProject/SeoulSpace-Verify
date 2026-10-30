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

      def start_check(type, thin_threshold_inches, direct_overlap_threshold_inches)
        @test_check_type = type.to_s
        @test_thin_threshold_inches = thin_threshold_inches.to_f
        @test_direct_overlap_threshold_inches = direct_overlap_threshold_inches.to_f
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
    :edges,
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
    @inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: FakeOrientationNativeBridge.new,
      edge_native_bridge: FakeEdgeNativeBridge.new
    )
  end

  class FakeOrientationNativeBridge
    attr_reader :contexts, :clear_count, :started

    def initialize(available: true, progresses: nil, &result_provider)
      @available = available
      @progresses = progresses
      @result_provider = result_provider || lambda do |contexts|
        Array(contexts).to_h { |context| [context[:persistent_id_path].to_s, []] }
      end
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
        completed: true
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

  class FakeEdgeNativeBridge
    attr_reader :contexts

    def available?
      true
    end

    def geometry_key(context)
      Array(context.fetch(:geometry_key)).map(&:to_s).join("\0")
    end

    def load_batch(contexts)
      @contexts = Array(contexts)
      @contexts.group_by { |context| geometry_key(context) }.length
    end

    def start_check
      true
    end

    def get_progress
      total = @contexts.group_by { |context| geometry_key(context) }.length
      { current: total, total: total, running: false, completed: true }
    end

    def get_results
      @contexts.group_by { |context| geometry_key(context) }.to_h do |key, _contexts|
        [key, { unnecessary_edge_count: 0, soft_edge: [] }]
      end
    end

    def get_edge_ids(_type)
      []
    end

    def clear_session
      true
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

  SplitPoint = Struct.new(:x, :y, :z)
  SplitVector = Struct.new(:x, :y, :z)
  SplitVertex = Struct.new(:position)

  class SplitLoop
    attr_reader :vertices

    def initialize(points, outer = true)
      @vertices = points.map { |point| SplitVertex.new(point) }
      @outer = outer
    end

    def outer?
      @outer
    end
  end

  class SplitEdge
    attr_accessor :faces

    def initialize
      @faces = []
      @erased = false
    end

    def typename
      'Edge'
    end

    def valid?
      !@erased
    end

    def erase!
      @erased = true
    end
  end

  class SplitFace
    attr_accessor :material, :back_material, :layer, :hidden
    attr_reader :outer_loop, :loops, :edges, :normal, :area

    def initialize(offset, area = 1.0)
      points = [
        SplitPoint.new(offset, 0, 0),
        SplitPoint.new(offset + 1, 0, 0),
        SplitPoint.new(offset, 1, 0)
      ]
      @outer_loop = SplitLoop.new(points)
      @loops = [@outer_loop]
      @edges = [SplitEdge.new]
      @edges.first.faces = [self]
      @normal = SplitVector.new(0, 0, 1)
      @area = area
      @erased = false
    end

    def typename
      'Face'
    end

    def hidden?
      @hidden == true
    end

    def valid?
      !@erased
    end

    def erase!
      @erased = true
    end
  end

  class SplitBuilderFace < SplitFace
    def initialize(points)
      super(points.first.x, 1.0)
      @outer_loop = SplitLoop.new(points)
      @loops = [@outer_loop]
    end

    def reverse!
      @normal = SplitVector.new(-normal.x, -normal.y, -normal.z)
      self
    end
  end

  class SplitBuilder
    def initialize(entities)
      @entities = entities
    end

    def add_face(points, holes: [])
      face = SplitBuilderFace.new(points)
      face.instance_variable_set(:@loops, [face.outer_loop] + holes.map { |hole| SplitLoop.new(hole, false) })
      @entities << face
      @entities.concat(face.edges)
      face
    end
  end

  class SplitEntities < Array
    attr_reader :add_group_arguments, :erase_batches

    def initialize(values = [])
      super()
      concat(values)
      @add_group_arguments = []
      @erase_batches = []
    end

    def add_group(*arguments)
      @add_group_arguments << arguments
      raise 'Existing entities must not be passed to add_group' unless arguments.empty?

      SplitGroup.new.tap { |group| self << group }
    end

    def build
      yield SplitBuilder.new(self)
      nil
    end

    def erase_entities(entities)
      batch = Array(entities).uniq
      @erase_batches << batch
      batch.each(&:erase!)
      delete_if { |entity| batch.include?(entity) }
      nil
    end
  end

  class SplitGroup
    attr_accessor :name, :layer, :transformation
    attr_reader :entities, :make_unique_count

    def initialize(name = '', entities = SplitEntities.new, transformation = nil)
      @name = name
      @entities = entities
      @transformation = transformation
      @make_unique_count = 0
    end

    def typename
      'Group'
    end

    def manifold?
      entities.any? { |entity| entity.typename == 'Face' && entity.valid? }
    end

    def make_unique
      @make_unique_count += 1
      self
    end
  end

  FakeDefinition = Struct.new(:name, :persistent_id, :entities, keyword_init: true)

  def test_rule_titles_and_descriptions_match_inspection_card_copy
    definitions = SeoulSpaceVerify::ModelingInspector::RULE_DEFINITIONS

    assert_equal %i[solid_leaf material edge tag reversed_face solid_overlap door_contact rm_modeling_overlap],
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

  def test_door_inspection_step_follows_solid_overlap
    inspector = Object.new
    inspector.define_singleton_method(:native_adjacency_plan?) { |_entries| false }
    session = SeoulSpaceVerify::ModelingInspector::InspectionSession.new(
      inspector,
      nil,
      [],
      [],
      [],
      %i[door_contact reversed_face solid_overlap rm_modeling_overlap],
      { solid_overlap: 'solid_overlap', rm_modeling_overlap: 'modeling_rm' },
      { solid_overlap: 0, rm_modeling_overlap: 0 },
      false,
      0,
      true,
      0
    )

    assert_equal %i[reversed_face solid_overlap door_contact rm_modeling_overlap],
                 session.instance_variable_get(:@steps).map { |step| step[:rule_id] }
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

  def test_missing_tag_message_is_short_and_catalog_guidance_is_present
    category = group('벽', entities: [])
    floor = group('지상1층', entities: [category])
    root = group('Modeling', entities: [floor])

    result = inspector_with_tag_catalog(format_only_tag_catalog).inspect(
      root, [], ['tag'], 'modeling', 'all', nil, [], 'subway'
    )
    checks = result[:rules].first[:checks].to_h { |check| [check[:id], check] }

    assert_equal '태그가 없습니다.', checks.fetch('tag_missing')[:items].first[:message]
    assert_equal 'tag_catalog.json 파일을 읽고 해석할 수 있는지 확인합니다. TagHelper에서 xlsx파일을 로드하세요',
                 checks.fetch('tag_catalog_error')[:description]
  end

  def test_rm_modeling_overlap_message_uses_short_element_names
    rm = group('Door RM', entities: [], solid: true)
    modeling = group('Structure', entities: [], solid: true)
    first = { group: rm, path: ['RM', 'Door RM'], instance_path: [rm] }
    second = { group: modeling, path: ['Modeling', 'Structure'],
               instance_path: [modeling], rm_modeling_obstacle_kind: :structure }

    @inspector.instance_variable_set(:@rules, @inspector.send(:build_rules))
    @inspector.send(:add_rm_modeling_overlap_issue, first, second, :door, :warning)
    result = @inspector.send(:rule_result, :rm_modeling_overlap)

    assert_equal '문 RM가 구조와 겹칩니다.', result[:items].first[:message]
  end

  def test_rm_modeling_overlap_treats_only_matching_door_and_window_pairs_as_normal
    assert_equal :normal, @inspector.send(:rm_modeling_overlap_disposition, :door, :door)
    assert_equal :normal, @inspector.send(:rm_modeling_overlap_disposition, :window, :window)

    %i[other door window stair].product(%i[structure door window movement]).each do |rm_kind, modeling_kind|
      next if (rm_kind == :door && modeling_kind == :door) ||
              (rm_kind == :window && modeling_kind == :window)

      assert_equal :warning,
                   @inspector.send(:rm_modeling_overlap_disposition, rm_kind, modeling_kind),
                   "Expected #{rm_kind} ↔ #{modeling_kind} to be a warning"
    end
  end

  def test_rm_modeling_overlap_failure_is_a_warning
    rm = group('Door RM', entities: [], solid: true)
    modeling = group('Structure', entities: [], solid: true)
    first = { group: rm, path: ['RM', 'Door RM'], instance_path: [rm] }
    second = { group: modeling, path: ['Modeling', 'Structure'], instance_path: [modeling] }

    @inspector.instance_variable_set(:@rules, @inspector.send(:build_rules))
    @inspector.send(:add_rm_modeling_overlap_failure, first, second, :door, 'Boolean failed')
    rule = @inspector.send(:rule_result, :rm_modeling_overlap)

    assert_equal 1, rule[:count]
    assert_equal 1, rule[:severity_groups].length
    assert_equal 'warning', rule[:severity_groups].first[:severity]
    assert_equal 1, rule[:severity_groups].first[:count]
    assert_equal 'rm_modeling_overlap_check_failed', rule[:items].first[:code]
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
    assert_equal 'warning', edge_check[:severity]
    assert_equal 0, edge_check[:count]
    assert_empty edge_check[:items]

    raw_issue = solid_checks.fetch('raw_geometry')[:items].first
    assert_equal root.persistent_id.to_s, raw_issue[:focus_pid_path]

    non_solid_issue = solid_checks.fetch('non_solid_leaf')[:items].first
    assert_equal [root, leaf, component].map(&:persistent_id).join('.'),
                 non_solid_issue[:focus_pid_path]
    assert_equal 'Solid가 아닙니다.', non_solid_issue[:message]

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
    faces = 2.times.map { entity('Face', material: material, back_material: material) }
    root = group('Transparent leaf', entities: faces, solid: true)

    result = @inspector.inspect(root)
    material_rule = result[:rules].find { |rule| rule[:id] == 'material' }

    assert_equal 0, material_rule[:count]
    assert_equal 1, texture.image_rep_calls
  end

  def test_modeling_warns_when_transparent_front_has_no_back_material
    transparent = FakeMaterial.new(alpha: 0.4, texture: nil, use_alpha: true)
    face = entity('Face', material: transparent)
    root = group('Transparent leaf', entities: [face], solid: true)

    result = @inspector.inspect(root, [], ['material'], 'modeling')
    material_rule = result[:rules].first
    missing_check = material_rule[:checks].find do |check|
      check[:id] == 'missing_back_face_material'
    end

    assert_equal 1, missing_check[:count]
    assert_equal 'warning', missing_check[:severity]
    assert_equal [face.persistent_id], missing_check[:entity_ids]
    assert_equal 0, result[:error_count]
    assert_equal 1, result[:warning_count]
    assert result[:passed]
  end

  def test_modeling_does_not_warn_when_opaque_front_has_no_back_material
    face = entity('Face', material: :opaque)
    root = group('Opaque leaf', entities: [face], solid: true)

    result = @inspector.inspect(root, [], ['material'], 'modeling')
    missing_check = result[:rules].first[:checks].find do |check|
      check[:id] == 'missing_back_face_material'
    end

    assert_equal 0, missing_check[:count]
    assert_equal 0, result[:warning_count]
  end

  def test_opaque_back_material_is_reported_even_when_front_is_transparent
    transparent = FakeMaterial.new(alpha: 0.4, texture: nil, use_alpha: true)
    face = entity('Face', material: transparent, back_material: :opaque)
    root = group('Transparent leaf', entities: [face], solid: true)

    result = @inspector.inspect(root, [], ['material'], 'modeling')
    back_check = result[:rules].first[:checks].find { |check| check[:id] == 'back_face_material' }

    assert_equal 1, back_check[:count]
    assert_equal [face.persistent_id], back_check[:entity_ids]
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
    assert_equal 'warning', missing_check[:severity]
    assert result[:passed]
    assert_equal 0, result[:error_count]
    assert_equal 1, result[:warning_count]
    assert_equal [missing_back.persistent_id], missing_check[:entity_ids]
    assert_equal root.persistent_id, missing_check[:items].first[:entity_id]
    assert_equal [missing_back.persistent_id], missing_check[:items].first[:entity_ids]
    assert_equal root.persistent_id.to_s, missing_check[:items].first[:focus_pid_path]
  end

  def test_rm_missing_back_material_requires_explicit_front_material
    missing_both = entity('Face')
    missing_back = entity('Face', material: :front)
    missing_front = entity('Face', back_material: :back)
    fully_painted = entity('Face', material: :front, back_material: :back)
    root = group('RM', entities: [missing_both, missing_back, missing_front, fully_painted], solid: true)

    result = @inspector.inspect(root, [], ['material'], 'rm')
    material_rule = result[:rules].first
    checks = material_rule[:checks].to_h { |check| [check[:id], check] }
    front_check = checks.fetch('unpainted_front_face')
    back_check = checks.fetch('missing_back_face_material')

    assert_equal 1, back_check[:count]
    assert_equal [missing_back.persistent_id], back_check[:entity_ids]
    assert_equal [missing_back.persistent_id], back_check[:items].first[:entity_ids]
    assert_equal 1, front_check[:count]
    assert_equal [missing_both.persistent_id, missing_front.persistent_id].sort,
                 front_check[:items].first[:entity_ids].sort
    assert_equal 2, material_rule[:count]
    assert_equal 1, result[:error_count]
    assert_equal 1, result[:warning_count]
  end

  def test_rm_inherited_front_material_does_not_trigger_missing_back_material
    inherited_only = entity('Face')
    explicit_front = entity('Face', material: :front)
    root = group('RM', entities: [inherited_only, explicit_front], solid: true, material: :inherited)

    result = @inspector.inspect(root, [], ['material'], 'rm')
    checks = result[:rules].first[:checks].to_h { |check| [check[:id], check] }

    assert_equal 0, checks.fetch('unpainted_front_face')[:count]
    assert_equal 1, checks.fetch('missing_back_face_material')[:count]
    assert_equal [explicit_front.persistent_id],
                 checks.fetch('missing_back_face_material')[:entity_ids]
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

  def test_opaque_back_material_is_reported_for_shared_definition_with_transparent_variant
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

    assert_equal 1, checks.fetch('back_face_material')[:count]
    assert_equal 0, checks.fetch('group_material')[:count]
  end

  def test_solid_component_instance_is_allowed_for_modeling
    component = entity('ComponentInstance', name: 'Window', manifold: true)
    leaf = group('Leaf', entities: [component])
    root = group('Modeling', entities: [leaf])

    result = @inspector.inspect(root, [], ['solid_leaf'], 'modeling')
    rule = result[:rules].first

    assert result[:passed]
    assert_equal 0, result[:issue_count]
    assert_equal 0, result[:error_count]
    assert_equal 0, result[:warning_count]
    assert_equal 0, rule[:error_count]
    assert_equal 0, rule[:warning_count]
  end

  def test_rm_solid_rule_ignores_component_instances
    broken_group = group('Broken Group', entities: [entity('Face')])
    solid_component = entity('ComponentInstance', name: 'Solid Component', manifold: true)
    non_solid_component = entity('ComponentInstance', name: 'Non-Solid Component')
    root = group('RM', entities: [broken_group, solid_component, non_solid_component])

    result = @inspector.inspect(root, [], ['solid_leaf'], 'rm')
    check = result[:rules].first[:checks].find { |item| item[:id] == 'non_solid_leaf' }

    assert_equal 1, result[:issue_count]
    assert_equal [broken_group.persistent_id], check[:entity_ids]
  end

  def test_rm_solid_rule_reports_disconnected_geometry_only_for_rm
    first_face = entity('Face')
    first_edge = entity('Edge', faces: [first_face])
    first_face.edges = [first_edge]
    second_face = entity('Face')
    second_edge = entity('Edge', faces: [second_face])
    second_face.edges = [second_edge]
    disconnected = group(
      'Solid3',
      entities: [first_face, first_edge, second_face, second_edge],
      solid: true
    )
    root = group('RM', entities: [disconnected])

    rm_result = @inspector.inspect(root, [], ['solid_leaf'], 'rm')
    disconnected_check = rm_result[:rules].first[:checks].find { |item| item[:id] == 'disconnected_solid' }

    refute rm_result[:passed]
    assert_equal 1, disconnected_check[:count]
    assert_equal disconnected.persistent_id, disconnected_check[:items].first[:entity_id]
    assert_equal 'Solid 내부에 서로 분리된 형상 2개가 있습니다.', disconnected_check[:items].first[:message]

    modeling_result = @inspector.inspect(root, [], ['solid_leaf'], 'modeling')
    refute modeling_result[:rules].first[:checks].any? { |item| item[:id] == 'disconnected_solid' }
  end

  def test_split_level_two_solid_rebuilds_every_shell_as_level_three_child_group
    first_face, first_edge = split_component(0, 1.0)
    second_face, second_edge = split_component(10, 2.0)
    source_entities = SplitEntities.new([first_face, first_edge, second_face, second_edge])
    source = SplitGroup.new('Tagged Solid', source_entities)
    context = {
      group: source,
      entities: source_entities.to_a,
      depth: 2,
      direct_tag_name: 'F01F01_IP_RM_23',
      parent: nil
    }

    created = @inspector.send(:split_disconnected_solid_context, context)
    children = source.entities.grep(SplitGroup)

    assert_equal 2, created
    assert_equal 1, source.make_unique_count
    assert_equal [[], []], source_entities.add_group_arguments
    assert_equal %w[Solid1 Solid2], children.map(&:name)
    assert children.all?(&:manifold?)
    assert_empty source.entities.grep(SplitFace)
    assert_equal [first_face, first_edge, second_face, second_edge], source_entities.erase_batches.flatten
  end

  def test_split_level_three_solid_keeps_largest_shell_and_adds_level_three_siblings
    first_face, first_edge = split_component(0, 1.0)
    second_face, second_edge = split_component(10, 3.0)
    third_face, third_edge = split_component(20, 2.0)
    source_entities = SplitEntities.new([
      first_face, first_edge,
      second_face, second_edge,
      third_face, third_edge
    ])
    solid1 = SplitGroup.new('Solid1', SplitEntities.new([SplitFace.new(30)]))
    solid2 = SplitGroup.new('Solid2', SplitEntities.new([SplitFace.new(40)]))
    source = SplitGroup.new('Solid3', source_entities, :source_transformation)
    tagged_layer = Object.new
    untagged_layer = Object.new
    model = Struct.new(:layers).new([untagged_layer])
    source.layer = tagged_layer
    source.define_singleton_method(:model) { model }
    parent_entities = SplitEntities.new([solid1, solid2, source])
    parent = SplitGroup.new('Tagged Container', parent_entities)
    context = {
      group: source,
      entities: source_entities.to_a,
      depth: 3,
      direct_tag_name: 'B08B08_IP_RM_23',
      parent: { group: parent, direct_tag_name: 'B08B08_ET_RM_01' }
    }

    created = @inspector.send(:split_disconnected_solid_context, context)
    solids = parent.entities.grep(SplitGroup)
    new_solids = solids - [solid1, solid2, source]

    assert_equal 3, created
    assert_equal [[], []], parent_entities.add_group_arguments
    assert_equal %w[Solid1 Solid2 Solid3 Solid4 Solid5], solids.map(&:name)
    assert_equal [second_face, second_edge], source.entities.to_a
    assert_same untagged_layer, source.layer
    assert new_solids.all?(&:manifold?)
    assert new_solids.all? { |group| group.transformation == :source_transformation }
    assert_equal [first_face, first_edge, third_face, third_edge], source_entities.erase_batches.flatten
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
    assert_equal 'Solid가 아닙니다.', issue[:message]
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

  def test_only_selected_rules_are_run_and_returned
    inspector = SeoulSpaceVerify::ModelingInspector.new
    leaf = group('Leaf', entities: [entity('Face', material: :front)], solid: true)
    root = group('Modeling', entities: [leaf])

    session = inspector.begin_inspection(root, [], ['solid_leaf'])
    event = session.advance

    assert session.complete?
    assert_equal 1, session.total_steps
    assert_equal 'solid_leaf', event[:rule][:id]
    assert_equal ['solid_leaf'], event[:inspection][:rules].map { |rule| rule[:id] }
  end

  def test_solid_overlap_requires_the_native_session_api
    inspector = SeoulSpaceVerify::ModelingInspector.new(Object.new)
    root = group('Modeling', entities: [group('Solid', entities: [entity('Face')], solid: true)])

    error = assert_raises(RuntimeError) { inspector.begin_inspection(root, [], ['solid_overlap']) }

    assert_equal 'Solid Overlap Native Inspector를 사용할 수 없습니다.', error.message
  end

  def test_native_orientation_is_the_default_and_reuses_existing_issue_path
    reversed_face = entity('Face', material: :front)
    leaf = group('Leaf', entities: [reversed_face], solid: true)
    root = group('Modeling', entities: [leaf])
    bridge = FakeOrientationNativeBridge.new do |contexts|
      { contexts.first[:persistent_id_path] => [reversed_face.persistent_id] }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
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
        { current: 1, total: 1, running: false, completed: true }
      ]
    ) { |contexts| { contexts.first[:persistent_id_path] => [] } }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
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

  def test_native_orientation_unavailable_fails_the_inspection
    face = entity('Face')
    leaf = group('Leaf', entities: [face], solid: true)
    root = group('Modeling', entities: [leaf])
    bridge = FakeOrientationNativeBridge.new(available: false)
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_native_bridge: bridge)

    error = assert_raises(RuntimeError) { inspector.inspect(root, [], ['reversed_face']) }

    assert_equal 'Orientation Native Extension을 불러올 수 없습니다.', error.message
    refute bridge.started
  end

  def test_missing_native_solid_result_fails_the_inspection
    first_face = entity('Face')
    second_face = entity('Face')
    first = group('First', entities: [first_face], solid: true)
    second = group('Second', entities: [second_face], solid: true)
    root = group('Modeling', entities: [first, second])
    bridge = FakeOrientationNativeBridge.new do |contexts|
      { contexts.first[:persistent_id_path] => [] }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_native_bridge: bridge)

    error = assert_raises(RuntimeError) { inspector.inspect(root, [], ['reversed_face']) }

    assert_includes error.message, 'Native orientation result is missing for'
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
    bridge = FakeOrientationNativeBridge.new do |contexts|
      { contexts.first[:persistent_id_path] => [] }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: bridge
    )

    result = inspector.inspect(root, [], ['reversed_face'])

    assert_equal [first], bridge.contexts.map { |context| context[:group] }
    assert_equal 0, result[:rules].first[:count]
  end

  def test_rm_edge_and_orientation_use_only_solid_groups
    solid_group = group('RM Group', entities: [entity('Face')], solid: true)
    definition = FakeDefinition.new(
      name: 'RM Component Definition',
      persistent_id: 946,
      entities: FakeEntities.new([entity('Face')])
    )
    solid_component = entity(
      'ComponentInstance',
      name: 'RM Component',
      definition: definition,
      manifold: true
    )
    root = group('RM', entities: [solid_group, solid_component])
    orientation_bridge = FakeOrientationNativeBridge.new
    edge_bridge = FakeEdgeNativeBridge.new
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: orientation_bridge,
      edge_native_bridge: edge_bridge
    )

    session = inspector.begin_inspection(root, [], %w[edge reversed_face], 'rm')

    assert_equal 1, session.solid_count
    assert_nil edge_bridge.contexts
    assert_nil orientation_bridge.contexts
    session.advance
    assert_equal [solid_group], edge_bridge.contexts.map { |context| context[:group] }
    session.advance
    assert_equal [solid_group], orientation_bridge.contexts.map { |context| context[:group] }
    session.cancel
  end

  def test_cancelling_native_orientation_clears_workers_and_session
    face = entity('Face')
    leaf = group('Leaf', entities: [face], solid: true)
    root = group('Modeling', entities: [leaf])
    bridge = FakeOrientationNativeBridge.new(
      progresses: [{ current: 0, total: 1, running: true, completed: false }]
    )
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: bridge
    )
    session = inspector.begin_inspection(root, [], ['reversed_face'])
    session.advance

    cancelled = session.cancel

    assert cancelled[:cancelled]
    assert_operator bridge.clear_count, :>=, 2
  end

  def test_door_contact_warns_unless_door_touches_exactly_two_non_door_window_rooms
    summaries = {
      'Door 정상' => { adjacent_count: 2, door_face_set_count: nil },
      'Door 확인' => { adjacent_count: 1, door_face_set_count: 1 }
    }
    prepared_contexts = nil
    door_inspector = Object.new
    door_inspector.define_singleton_method(:prepare) do |contexts, catalog:, building_type:|
      prepared_contexts = contexts
      raise 'catalog missing' unless catalog
      raise 'wrong building type' unless building_type == 'public'

      contexts.filter_map do |context|
        name = context[:group].name
        { context: context, summary: summaries.fetch(name) } if summaries.key?(name)
      end
    end
    door_inspector.define_singleton_method(:contact_summary) { |entry| entry[:summary] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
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
    component = entity('ComponentInstance', name: 'Door Component', manifold: true)
    root = group('RM', entities: [valid_door, invalid_door, component])

    result = inspector.inspect(root, [], ['door_contact'], 'rm', 'all', nil, [], 'public')
    rule = result[:rules].fetch(0)
    check = rule[:checks].find { |entry| entry[:id] == 'door_contact_one_rm_one_face_set' }

    assert result[:passed]
    assert_equal 1, result[:issue_count]
    assert_equal 1, result[:warning_count]
    assert_equal 0, result[:error_count]
    assert_equal 'door_contact', rule[:id]
    assert_equal 'warning', check[:severity]
    assert_equal 'door_contact_one_rm_one_face_set', check[:items].first[:code]
    assert_equal 'Door(Door 확인)가 RM 1개와 한 영역에서 접하고 있습니다.', check[:items].first[:message]
    assert_equal invalid_door.persistent_id, check[:items].first[:entity_id]
    assert prepared_contexts.all? { |context| context[:group].typename == 'Group' }
  end

  def test_door_contact_separates_no_room_and_three_or_more_rooms
    summaries = {
      'Door None' => { adjacent_count: 0, door_face_set_count: 0 },
      'Door Excess' => {
        adjacent_count: 3,
        adjacent_target_paths: %w[rm-path-a rm-path-b rm-path-c],
        door_face_set_count: nil
      }
    }
    door_inspector = Object.new
    door_inspector.define_singleton_method(:prepare) do |contexts, catalog:, building_type:|
      raise 'catalog missing' unless catalog
      raise 'wrong building type' unless building_type == 'public'

      contexts.filter_map do |context|
        summary = summaries[context[:group].name]
        { context: context, summary: summary } if summary
      end
    end
    door_inspector.define_singleton_method(:contact_summary) { |entry| entry[:summary] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::SolidOverlapInspector.new,
      -> { format_only_tag_catalog },
      door_inspector
    )
    no_room_door = group(
      'Door None',
      entities: [entity('Face')],
      solid: true,
      layer: FakeLayer.new(true, 'F01F01_RM_DR')
    )
    excess_room_door = group(
      'Door Excess',
      entities: [entity('Face')],
      solid: true,
      layer: FakeLayer.new(true, 'F01F01_RM_DR')
    )
    root = group('RM', entities: [no_room_door, excess_room_door])

    result = inspector.inspect(root, [], ['door_contact'], 'rm', 'all', nil, [], 'public')
    checks = result[:rules].fetch(0)[:checks].to_h { |check| [check[:id], check] }
    none_item = checks.fetch('door_contact_none')[:items].first
    excess_item = checks.fetch('door_contact_excess')[:items].first

    assert_equal 2, result[:issue_count]
    assert_equal 2, result[:warning_count]
    assert_equal 'door_contact_none', none_item[:code]
    assert_equal no_room_door.persistent_id, none_item[:entity_id]
    assert_equal 'door_contact_excess', excess_item[:code]
    assert_equal excess_room_door.persistent_id, excess_item[:entity_id]
    assert_equal [
      excess_item[:focus_pid_path],
      'rm-path-a',
      'rm-path-b',
      'rm-path-c'
    ], excess_item[:focus_pid_paths]
  end

  def test_native_door_adjacency_is_polled_and_converted_to_existing_issue
    calls = []
    progress_calls = 0
    door_inspector = Object.new
    door_inspector.define_singleton_method(:prepare) do |contexts, catalog:, building_type:|
      raise 'catalog missing' unless catalog
      raise 'wrong building type' unless building_type == 'public'

      door_context = contexts.find { |context| context[:group].name == 'Door 확인' }
      key = door_context[:persistent_id_path]
      @test_key = key
      {
        native: true,
        total: 1,
        doors_by_key: { key => { context: door_context, kind: :door } },
        targets_by_key: { 'target' => { context: {} } }
      }
    end
    door_inspector.define_singleton_method(:native_plan?) { |value| value.is_a?(Hash) && value[:native] }
    door_inspector.define_singleton_method(:start_native_check) { calls << :start }
    door_inspector.define_singleton_method(:native_progress) do
      progress_calls += 1
      progress_calls == 1 ? { current: 0, total: 1, completed: false } : { current: 1, total: 1, completed: true }
    end
    door_inspector.define_singleton_method(:native_results) do
      { @test_key => { adjacent_count: 1, adjacent_target_keys: ['target'] } }
    end
    door_inspector.define_singleton_method(:contact_summary) do |_entry, candidates:|
      raise 'target missing' unless candidates.length == 1

      { adjacent_count: 1, door_face_set_count: 2 }
    end
    door_inspector.define_singleton_method(:repairable_door_entity_ids) do |doors, rooms|
      raise 'repair target missing' unless rooms.length == 1

      doors.map { |door| door.dig(:context, :group, :persistent_id).to_s }
    end
    door_inspector.define_singleton_method(:clear_session) { calls << :clear }
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::SolidOverlapInspector.new,
      -> { format_only_tag_catalog },
      door_inspector
    )
    invalid_door = group(
      'Door 확인',
      entities: [entity('Face')],
      solid: true,
      layer: FakeLayer.new(true, 'F01F01_RM_DR')
    )
    root = group('RM', entities: [invalid_door])

    session = inspector.begin_inspection(root, [], ['door_contact'], 'rm', 'all', nil, [], 'public')
    pending = session.advance
    completed = session.advance
    check = completed[:inspection][:rules].first[:checks].find do |entry|
      entry[:id] == 'door_contact_one_rm_multiple_face_sets'
    end
    item = check[:items].first

    refute pending[:completed]
    assert completed[:completed]
    assert_equal %i[start clear], calls
    assert_equal 'door_contact_one_rm_multiple_face_sets', item[:code]
    assert_equal 'Door(Door 확인)가 RM 1개와 2곳에서 접하고 있습니다.', item[:message]
    assert_equal invalid_door.persistent_id, item[:entity_id]
    assert item[:repairable]
    assert_equal [invalid_door.persistent_id], check[:repairable_entity_ids]
  end

  def test_native_overlap_skips_rejected_geometry_and_reports_separate_pid_issue
    bridge = Object.new
    loads = []
    bridge.define_singleton_method(:load_modeling_batch) do |contexts|
      loads << contexts.map { |context| context[:group].name }
      contexts.count { |context| context[:group].name != 'Rejected Solid' }
    end
    bridge.define_singleton_method(:load_rm_batch) { |_contexts| 0 }
    bridge.define_singleton_method(:start_check) do |_type, _thin, _direct|
      @started = true
    end
    bridge.define_singleton_method(:get_progress) do
      { current: 1, total: 1, running: false, completed: true,
        overlap_keys: [], direct_overlap_keys: [] }
    end
    bridge.define_singleton_method(:release_solid_pools) { true }
    bridge.define_singleton_method(:clear_session) { true }

    inspector = SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::SolidOverlapInspector.new(bridge)
    )
    first = group('Accepted A', entities: [entity('Face')], solid: true)
    rejected = group('Rejected Solid', entities: [entity('Face')], solid: true)
    second = group('Accepted B', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, rejected, second])

    result = inspector.inspect(root, [], ['solid_overlap'])

    assert result[:ok]
    refute result[:passed]
    assert_equal 1, result[:issue_count]
    assert_equal %w[solid_overlap native_overlap_load_failed], result[:rules].map { |rule| rule[:id] }
    assert_equal 0, result[:rules].first[:count]
    failure = result[:rules].last
    assert_equal 'Native 인식 실패', failure[:title]
    assert_equal 'completed', failure[:status]
    assert_equal 1, failure[:count]
    item = failure[:items].first
    assert_equal rejected.persistent_id, item[:entity_id]
    assert_equal [root.persistent_id, rejected.persistent_id].join('.'), item[:focus_pid_path]
    assert_includes item[:path], 'Rejected Solid'
    assert_equal ['Accepted A', 'Accepted B'], loads.last
  end

  def test_native_overlap_is_polled_then_confirmed_by_sketchup_and_cached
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
    overlap_inspector.define_singleton_method(:start_check) { |type, _thin_threshold, _direct_threshold| calls << [:start, type] }
    overlap_inspector.define_singleton_method(:progress) do
      progress_calls += 1
      if progress_calls == 1
        { current: 0, total: 1, running: true, completed: false }
      else
        { current: 1, total: 1, running: false, completed: true, overlap_keys: [@test_overlap_key] }
      end
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) do |contexts, target_entities|
      calls << [:verify_begin, contexts.length, target_entities]
      true
    end
    overlap_inspector.define_singleton_method(:verify_candidate) do |type, key, _first, _second, _target, _parent|
      calls << [:verify, type, key]
      {
        ok: true,
        overlap: true,
        native_volume: 0.002314,
        sketchup_volume: 0.001,
        volume: 0.001,
        geometry: { triangles: [:sketchup_triangle], lines: [] }
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) do
      calls << [:verify_end]
      true
    end
    overlap_inspector.define_singleton_method(:release_solid_pools) do
      calls << [:release]
      true
    end
    overlap_inspector.define_singleton_method(:clear_session) { calls << [:clear] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector)
    first = group('First', entities: [entity('Face')], solid: true)
    second = group('Second', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, second])

    session = inspector.begin_inspection(root, [], ['solid_overlap'])
    native_pending = session.advance
    sketchup_ready = session.advance
    completed = session.advance
    paths = completed[:inspection][:rules].first[:items].first[:focus_pid_paths]

    refute native_pending[:completed]
    assert_equal 1, native_pending[:stage]
    assert_equal 2, native_pending[:stage_count]
    assert_equal 0, native_pending[:stage_current]
    assert_equal 1, native_pending[:stage_total]
    assert_equal 0.0, native_pending[:rule_progress]

    refute sketchup_ready[:completed]
    assert_equal 2, sketchup_ready[:stage]
    assert_equal 0, sketchup_ready[:stage_current]
    assert_equal 1, sketchup_ready[:stage_total]
    assert_equal 0.5, sketchup_ready[:rule_progress]
    assert_includes sketchup_ready[:label], 'SketchUp 2차 검증'

    assert completed[:completed]
    assert_equal 2, completed[:stage]
    assert_equal 1, completed[:stage_current]
    assert_equal 1, completed[:stage_total]
    assert_equal 1.0, completed[:rule_progress]
    assert_equal 1, completed[:inspection][:rules].first[:count]
    assert_equal '두 요소가 겹칩니다.', completed[:inspection][:rules].first[:items].first[:message]
    assert_equal [:load, :start, :verify_begin, :verify, :verify_end, :release], calls.map(&:first)
    record = inspector.overlap_record(paths.reverse, 'modeling')
    assert_equal 0.001, record[:volume]
    assert_equal 0.002314, record[:native_volume]
    assert_equal 0.001, record[:sketchup_volume]
    assert_equal({ triangles: [:sketchup_triangle], lines: [] }, record[:geometry])
    assert_equal 'modeling', record[:native_type]
    assert_equal paths.sort.join(':'), record[:pair_key]

    inspector.inspect(root, [], ['solid_leaf'], 'modeling', 'all',
                      preserve_overlap_records: true)
    assert_same record, inspector.overlap_record(paths, 'modeling')
  end

  def test_direct_native_overlap_is_accepted_before_sketchup_stage
    calls = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      modeling_solids = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      @test_overlap_key = modeling_solids.map { |context| context[:persistent_id_path] }.sort.join(':')
      calls << [:load, modeling_solids.length, rm_contexts.length]
      { modeling: modeling_solids.length, rm: rm_contexts.length }
    end
    overlap_inspector.define_singleton_method(:start_check) do |type, _thin_threshold, _direct_threshold|
      calls << [:start, type]
      true
    end
    overlap_inspector.define_singleton_method(:progress) do
      {
        current: 1,
        total: 1,
        running: false,
        completed: true,
        overlap_keys: [@test_overlap_key],
        direct_overlap_keys: [@test_overlap_key],
        non_positive_volume_count: 0,
        thin_count: 0,
        thick_count: 0,
        direct_overlap_count: 1,
        uncertain_count: 0,
        failed_count: 0
      }
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) do |_contexts, _target|
      calls << [:verify_begin]
      true
    end
    overlap_inspector.define_singleton_method(:verify_candidate) do |type, key, _first, _second, _target, _parent|
      calls << [:direct, type, key]
      {
        ok: true,
        overlap: true,
        direct_overlap: true,
        native_volume: 0.002314,
        volume: 0.002314,
        geometry: { triangles: [:native_triangle], lines: [] }
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) do
      calls << [:verify_end]
      true
    end
    overlap_inspector.define_singleton_method(:release_solid_pools) do
      calls << [:release]
      true
    end
    overlap_inspector.define_singleton_method(:clear_session) { calls << [:clear] }

    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector)
    first = group('First', entities: [entity('Face')], solid: true)
    second = group('Second', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, second])

    result = inspector.inspect(root, [], ['solid_overlap'])
    item = result[:rules].first[:items].first
    record = inspector.overlap_record(item[:focus_pid_paths], 'modeling')

    assert_equal 1, result[:rules].first[:count]
    assert_equal [:clear, :load, :start, :direct, :release], calls.map(&:first)
    refute_includes calls.map(&:first), :verify_begin
    refute_includes calls.map(&:first), :verify_end
    assert record[:direct_overlap]
    assert_equal 0.002314, record[:volume]
    assert_equal 0.002314, record[:native_volume]
    refute record.key?(:sketchup_volume)
    assert_equal({ triangles: [:native_triangle], lines: [] }, record[:geometry])
  end

  def test_overlap_records_are_partitioned_by_inspection_type
    inspector = SeoulSpaceVerify::ModelingInspector.new
    modeling_result = {
      volume: 1.0,
      native_volume: 1.1,
      sketchup_volume: 1.0,
      geometry: { triangles: [:modeling], lines: [] }
    }
    rm_result = {
      volume: 2.0,
      native_volume: 2.1,
      sketchup_volume: 2.0,
      geometry: { triangles: [:rm], lines: [] }
    }

    inspector.instance_variable_set(:@inspection_type, 'modeling')
    inspector.send(:cache_confirmed_overlap, '10:20', 'modeling', modeling_result)
    inspector.instance_variable_set(:@inspection_type, 'rm')
    inspector.send(:cache_confirmed_overlap, '10:20', 'rm', rm_result)

    modeling_record = inspector.overlap_record(%w[20 10], 'modeling')
    rm_record = inspector.overlap_record(%w[10 20], 'rm')

    assert_equal 1.0, modeling_record[:volume]
    assert_equal({ triangles: [:modeling], lines: [] }, modeling_record[:geometry])
    assert_equal 2.0, rm_record[:volume]
    assert_equal({ triangles: [:rm], lines: [] }, rm_record[:geometry])
  end

  def test_begin_inspection_resets_only_current_overlap_cache
    inspector = SeoulSpaceVerify::ModelingInspector.new
    result = {
      volume: 1.0,
      native_volume: 1.0,
      sketchup_volume: 1.0,
      geometry: { triangles: [:triangle], lines: [] }
    }

    inspector.instance_variable_set(:@inspection_type, 'modeling')
    inspector.send(:cache_confirmed_overlap, '10:20', 'modeling', result)
    inspector.instance_variable_set(:@inspection_type, 'rm')
    inspector.send(:cache_confirmed_overlap, '30:40', 'rm', result)

    root = group('Modeling', entities: [group('Solid', entities: [entity('Face')], solid: true)])
    inspector.begin_inspection(root, [], ['solid_leaf'], 'modeling')

    assert_nil inspector.overlap_record(%w[10 20], 'modeling')
    refute_nil inspector.overlap_record(%w[30 40], 'rm')
  end

  def test_sketchup_overlap_stage_advances_one_candidate_per_session_tick
    verify_calls = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      solids = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      @test_overlap_keys = [
        [solids[0][:persistent_id_path], solids[1][:persistent_id_path]].map(&:to_s).sort.join(':'),
        [solids[1][:persistent_id_path], solids[2][:persistent_id_path]].map(&:to_s).sort.join(':')
      ]
      { modeling: solids.length, rm: rm_contexts.length }
    end
    overlap_inspector.define_singleton_method(:start_check) { |_type, _thin_threshold, _direct_threshold| true }
    overlap_inspector.define_singleton_method(:progress) do
      { current: 3, total: 3, running: false, completed: true, overlap_keys: @test_overlap_keys }
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) { |_contexts, _target| true }
    overlap_inspector.define_singleton_method(:verify_candidate) do |_type, key, _first, _second, _target, _parent|
      verify_calls << key
      {
        ok: true,
        overlap: false,
        native_volume: 1.0e-12,
        sketchup_volume: 0.0,
        volume: 0.0,
        geometry: nil
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) { true }
    overlap_inspector.define_singleton_method(:release_solid_pools) { true }
    overlap_inspector.define_singleton_method(:clear_session) { true }

    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector)
    solids = 3.times.map { |index| group("Solid #{index}", entities: [entity('Face')], solid: true) }
    root = group('Modeling', entities: solids)
    session = inspector.begin_inspection(root, [], ['solid_overlap'])

    ready = session.advance

    assert_equal 0, verify_calls.length
    assert_equal 2, ready[:stage]
    assert_equal 0, ready[:stage_current]
    assert_equal 2, ready[:stage_total]
    assert_equal 0.5, ready[:rule_progress]

    first = session.advance
    assert_equal 1, verify_calls.length
    refute first[:completed]
    assert_equal 1, first[:stage_current]
    assert_equal 2, first[:stage_total]
    assert_equal 0.75, first[:rule_progress]

    completed = session.advance
    assert_equal 2, verify_calls.length
    assert completed[:completed]
    assert_equal 2, completed[:stage_current]
    assert_equal 2, completed[:stage_total]
    assert_equal 1.0, completed[:rule_progress]
  end

  def test_native_modeling_overlap_candidate_rejected_by_sketchup_is_not_reported
    calls = []
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      modeling_solids = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      @test_overlap_key = modeling_solids.map { |context| context[:persistent_id_path] }.sort.join(':')
      { modeling: modeling_solids.length, rm: rm_contexts.length }
    end
    overlap_inspector.define_singleton_method(:start_check) { |_type, _thin_threshold, _direct_threshold| true }
    overlap_inspector.define_singleton_method(:progress) do
      { current: 1, total: 1, running: false, completed: true, overlap_keys: [@test_overlap_key] }
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) { |_contexts, _target| true }
    overlap_inspector.define_singleton_method(:verify_candidate) do |type, key, _first, _second, _target, _parent|
      calls << [:verify, type, key]
      {
        ok: true,
        overlap: false,
        native_volume: 8.16e-14,
        sketchup_volume: 0.0,
        volume: 0.0,
        geometry: nil
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) { true }
    overlap_inspector.define_singleton_method(:release_solid_pools) { true }
    overlap_inspector.define_singleton_method(:clear_session) { true }
    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector)
    first = group('First', entities: [entity('Face')], solid: true)
    second = group('Second', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, second])

    result = inspector.inspect(root, [], ['solid_overlap'])

    assert_equal 0, result[:rules].first[:count]
    assert_equal 0, result[:issue_count]
    assert_equal 'modeling', calls.first[1]
  end

  def test_native_rm_overlap_candidate_is_confirmed_by_same_sketchup_stage
    calls = []
    loaded_rm_contexts = nil
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      loaded_rm_contexts = rm_contexts
      rm_solids = rm_contexts.select { |context| context[:leaf] && context[:solid] }
      @test_overlap_key = rm_solids.map { |context| context[:persistent_id_path] }.sort.join(':')
      { modeling: modeling_contexts.length, rm: rm_solids.length }
    end
    overlap_inspector.define_singleton_method(:start_check) { |_type, _thin_threshold, _direct_threshold| true }
    overlap_inspector.define_singleton_method(:progress) do
      { current: 1, total: 1, running: false, completed: true, overlap_keys: [@test_overlap_key] }
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) { |_contexts, _target| true }
    overlap_inspector.define_singleton_method(:verify_candidate) do |type, key, _first, _second, _target, _parent|
      calls << [:verify, type, key]
      {
        ok: true,
        overlap: true,
        native_volume: 0.002,
        sketchup_volume: 0.001,
        volume: 0.001,
        geometry: { triangles: [:rm_intersection], lines: [] }
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) { true }
    overlap_inspector.define_singleton_method(:release_solid_pools) { true }
    overlap_inspector.define_singleton_method(:clear_session) { true }
    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector)
    first = group('RM First', entities: [entity('Face')], solid: true)
    second = group('RM Second', entities: [entity('Face')], solid: true)
    component = entity('ComponentInstance', name: 'RM Component', manifold: true)
    root = group('RM', entities: [first, second, component])

    result = inspector.inspect(root, [], ['solid_overlap'], 'rm')

    assert_equal 1, result[:rules].first[:count]
    assert_equal 'rm', calls.first[1]
    assert_equal [first, second], loaded_rm_contexts.map { |context| context[:group] }
  end

  def test_native_rm_modeling_candidate_is_confirmed_by_same_sketchup_stage
    calls = []
    loaded_modeling_contexts = nil
    loaded_rm_contexts = nil
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      loaded_modeling_contexts = modeling_contexts
      loaded_rm_contexts = rm_contexts
      modeling_solids = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      rm_solids = rm_contexts.select { |context| context[:leaf] && context[:solid] }
      @test_overlap_key = [modeling_solids.first[:persistent_id_path], rm_solids.first[:persistent_id_path]].map(&:to_s).sort.join(':')
      { modeling: modeling_solids.length, rm: rm_solids.length }
    end
    overlap_inspector.define_singleton_method(:start_check) { |_type, _thin_threshold, _direct_threshold| true }
    overlap_inspector.define_singleton_method(:progress) do
      { current: 1, total: 1, running: false, completed: true, overlap_keys: [@test_overlap_key] }
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) { |_contexts, _target| true }
    overlap_inspector.define_singleton_method(:verify_candidate) do |type, key, _first, _second, _target, _parent|
      calls << [:verify, type, key]
      {
        ok: true,
        overlap: true,
        native_volume: 0.002,
        sketchup_volume: 0.001,
        volume: 0.001,
        geometry: { triangles: [:cross_intersection], lines: [] }
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) { true }
    overlap_inspector.define_singleton_method(:release_solid_pools) { true }
    overlap_inspector.define_singleton_method(:clear_session) { true }

    catalog = Object.new
    catalog.define_singleton_method(:normalize_building_type) { |_type| 'subway' }
    catalog.define_singleton_method(:rm_kind) { |_tag, building_type:| building_type && :door }
    catalog.define_singleton_method(:modeling_kind) { |_tag, building_type:| building_type && :structure }

    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector, -> { catalog })
    rm_solid = group('RM Solid', entities: [entity('Face')], solid: true)
    rm_component = entity('ComponentInstance', name: 'RM Component', manifold: true)
    modeling_solid = group('Modeling Solid', entities: [entity('Face')], solid: true)
    modeling_component = entity('ComponentInstance', name: 'Modeling Component', manifold: true)
    rm_root = group('RM', entities: [rm_solid, rm_component])
    modeling_root = group('Modeling', entities: [modeling_solid, modeling_component])

    result = inspector.inspect(
      rm_root,
      [],
      ['rm_modeling_overlap'],
      'rm',
      'all',
      modeling_root,
      [],
      'subway'
    )

    assert_equal 1, result[:rules].first[:count]
    assert result[:passed]
    assert_equal 0, result[:error_count]
    assert_equal 1, result[:warning_count]
    assert_equal 1, result[:rules].first[:severity_groups].first[:count]
    assert_equal 'modeling_rm', calls.first[1]
    modeling_solids = loaded_modeling_contexts.select { |context| context[:leaf] && context[:solid] }
    assert_equal [modeling_solid, modeling_component], modeling_solids.map { |context| context[:group] }
    assert_equal [rm_solid], loaded_rm_contexts.map { |context| context[:group] }
  end

  def test_overlap_completion_logs_native_and_sketchup_summary
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:load_session) do |modeling_contexts:, rm_contexts:|
      solids = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      @test_overlap_key = solids.map { |context| context[:persistent_id_path] }.sort.join(':')
      { modeling: solids.length, rm: rm_contexts.length }
    end
    overlap_inspector.define_singleton_method(:start_check) { |_type, _thin_threshold, _direct_threshold| true }
    overlap_inspector.define_singleton_method(:progress) do
      {
        current: 1,
        total: 1,
        running: false,
        completed: true,
        overlap_keys: [@test_overlap_key],
        non_positive_volume_count: 0,
        thin_count: 0,
        thick_count: 1,
        direct_overlap_count: 0,
        uncertain_count: 0,
        failed_count: 0
      }
    end
    overlap_inspector.define_singleton_method(:begin_verification_session) { |_contexts, _target| true }
    overlap_inspector.define_singleton_method(:verify_candidate) do |_type, _key, _first, _second, _target, _parent|
      {
        ok: true,
        overlap: false,
        native_volume: 1.0e-6,
        sketchup_volume: 0.0,
        volume: 0.0,
        geometry: nil
      }
    end
    overlap_inspector.define_singleton_method(:end_verification_session) { true }
    overlap_inspector.define_singleton_method(:release_solid_pools) { true }
    overlap_inspector.define_singleton_method(:clear_session) { true }

    inspector = SeoulSpaceVerify::ModelingInspector.new(overlap_inspector)
    first = group('First', entities: [entity('Face')], solid: true)
    second = group('Second', entities: [entity('Face')], solid: true)
    root = group('Modeling', entities: [first, second])

    output, = capture_io do
      inspector.inspect(root, [], ['solid_overlap'])
    end

    assert_includes output, '[SeoulSpace Verify] Overlap Inspection Summary'
    assert_includes output, 'Native Volume <= 0: 0'
    assert_includes output, 'Native Thin: 0'
    assert_includes output, 'Native Thick: 1'
    assert_includes output, 'Native Direct Overlap: 0'
    assert_includes output, 'Native Uncertain: 0'
    assert_includes output, 'SketchUp Normal: 1'
    assert_includes output, 'Final Overlap: 0'
  end


  private

  def split_component(offset, area)
    face = SplitFace.new(offset, area)
    [face, face.edges.first]
  end

  def format_only_tag_catalog
    SeoulSpaceVerify::RmModelingTagCatalog.new([], source: :fallback)
  end

  def inspector_with_tag_catalog(catalog)
    SeoulSpaceVerify::ModelingInspector.new(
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
    edges: nil,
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
      edges: edges,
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
    edges: nil,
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
      edges: edges,
      normal: normal,
      definition: definition
    )
  end
end
