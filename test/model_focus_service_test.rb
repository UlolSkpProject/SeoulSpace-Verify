# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/services/model_focus_service'

class ModelFocusServiceTest < Minitest::Test
  FakeEntity = Struct.new(:valid?)

  FakeFace = Struct.new(:valid?) do
    def typename
      'Face'
    end
  end

  class FakeSelection < Array
    def add(entities)
      concat(Array(entities))
    end
  end

  class FakeModel
    attr_reader :selection, :rendering_options, :requested_paths

    def initialize(active_path:, selection:, inactive_hidden:, draw_hidden_objects: true)
      @active_path = active_path
      @selection = FakeSelection.new(selection)
      @rendering_options = {
        'InactiveHidden' => inactive_hidden,
        'DrawHiddenObjects' => draw_hidden_objects,
        'ROPDrawHiddenObjects' => draw_hidden_objects,
        'ROPDrawHiddenGeometry' => true,
        'ModelTransparency' => false
      }
      @requested_paths = []
    end

    def active_path
      @active_path
    end

    def active_path=(path)
      @active_path = path
      @selection.clear
    end

    def instance_path_from_pid_path(path)
      @requested_paths << path
      path == 'missing' ? nil : ["resolved:#{path}"]
    end
  end

  class FakeLayer
    attr_accessor :visible

    def initialize(visible = true)
      @visible = visible
    end

    def visible?
      @visible
    end

    def valid?
      true
    end
  end

  class TreeEntity
    attr_accessor :hidden
    attr_reader :entities, :layer, :typename

    def initialize(children = [], hidden: false, layer: FakeLayer.new, typename: 'Group')
      @entities = children
      @hidden = hidden
      @layer = layer
      @typename = typename
    end

    def hidden?
      @hidden
    end

    def valid?
      true
    end
  end

  class FakeView
    FakeCamera = Struct.new(:perspective) do
      def perspective?
        perspective == true
      end
    end

    attr_reader :zoomed, :invalidated, :zoom_extents_count, :camera

    def initialize(perspective: true)
      @camera = FakeCamera.new(perspective)
      @zoom_extents_count = 0
    end

    def zoom(entities)
      @zoomed = entities
    end

    def zoom_extents
      @zoom_extents_count += 1
    end

    def invalidate
      @invalidated = true
    end
  end

  class FaceFocusModel < FakeModel
    attr_reader :active_view

    def initialize(face:, **options)
      super(**options)
      @face = face
      @active_view = FakeView.new
    end

    def find_entity_by_persistent_id(persistent_id)
      persistent_id == 42 ? @face : nil
    end
  end

  class GroupEntityFocusModel < FakeModel
    attr_reader :active_entities, :active_view

    def initialize(active_entities:, **options)
      super(**options)
      @active_entities = active_entities
      @active_view = FakeView.new
    end
  end

  class FakeActionSender
    attr_reader :actions

    def initialize
      @actions = []
    end

    def send_action(action)
      @actions << action
      true
    end
  end

  class PairModel < FakeModel
    attr_reader :entities, :active_view

    def initialize(entities:, paths:, **options)
      super(**options)
      @entities = entities
      @paths = paths
      @active_view = FakeView.new
      @rendering_options['DrawHiddenGeometry'] = true
      @rendering_options['DrawHiddenObjects'] = true
      @rendering_options['ROPDrawHiddenObjects'] = true
      @rendering_options['ROPDrawHiddenGeometry'] = true
      @rendering_options['ModelTransparency'] = false
    end

    def instance_path_from_pid_path(path)
      @requested_paths << path
      @paths[path]
    end
  end

  def test_focus_and_restore_preserve_the_original_model_state
    selected = FakeEntity.new(true)
    original_path = [:existing_context]
    model = FakeModel.new(
      active_path: original_path,
      selection: [selected],
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    assert service.focus_entities(
      model,
      visible_paths: ['10.20'], hide_others: false, active_path: '10.20', view: :keep, zoom: :none
    )[:ok]
    assert_equal ['resolved:10.20'], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal true, model.rendering_options['DrawHiddenObjects']

    assert service.focus_entities(
      model,
      visible_paths: ['10.30'], hide_others: false, active_path: '10.30', view: :keep, zoom: :none
    )[:ok]
    assert_equal ['resolved:10.30'], model.active_path

    result = service.restore

    assert result[:ok]
    assert result[:restored]
    assert_equal original_path, model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal [selected], model.selection
  end

  def test_component_instance_selection_enters_parent_context_and_selects_instance
    component = Struct.new(:typename) do
      def valid?
        true
      end
    end.new('ComponentInstance')
    parent = Object.new
    original = FakeEntity.new(true)
    model = FakeModel.new(
      active_path: [:existing_context],
      selection: [original],
      inactive_hidden: false
    )
    model.define_singleton_method(:instance_path_from_pid_path) do |path|
      @requested_paths << path
      [parent, component]
    end
    service = SeoulSpaceVerify::ModelFocusService.new

    result = service.focus_entities(
      model,
      visible_paths: ['10.20.30'], selection_paths: ['10.20.30'], hide_others: false,
      active_path: :parent, view: :keep, zoom: :none
    )

    assert result[:ok]
    assert_equal [parent], model.active_path
    assert_equal [component], model.selection
    assert_equal ['10.20.30'], model.requested_paths
  end

  def test_select_visibles_selects_the_visible_container_in_its_parent_context
    target = TreeEntity.new
    root = TreeEntity.new([target])
    model = PairModel.new(
      entities: [root],
      paths: { '1.2' => [root, target] },
      active_path: nil,
      selection: [],
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    result = service.focus_entities(
      model,
      visible_paths: ['1.2'], select_visibles: true, hide_others: false,
      active_path: :parent, view: :keep, zoom: :none
    )

    assert result[:ok]
    assert_equal [root], model.active_path
    assert_equal [target], model.selection
  end

  def test_solid_group_focus_hides_rest_and_hidden_objects_then_restores
    selected = FakeEntity.new(true)
    original_path = [:existing_context]
    model = FakeModel.new(
      active_path: original_path,
      selection: [selected],
      inactive_hidden: false,
      draw_hidden_objects: true
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    result = service.focus_entities(
      model,
      visible_paths: ['10.20'], hide_others: true, active_path: '10.20', view: :keep, zoom: :extents
    )

    assert result[:ok]
    assert_equal ['resolved:10.20'], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal false, model.rendering_options['DrawHiddenObjects']

    restored = service.restore

    assert restored[:ok]
    assert restored[:restored]
    assert_equal original_path, model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal true, model.rendering_options['DrawHiddenObjects']
    assert_equal [selected], model.selection
  end

  def test_rm_floor_focus_shows_only_the_doors_floor_and_restores
    selected = FakeEntity.new(true)
    hidden_face_layer = FakeLayer.new(false)
    hidden_face = TreeEntity.new([], hidden: true, layer: hidden_face_layer, typename: 'Face')
    door = TreeEntity.new([hidden_face], hidden: true)
    room = TreeEntity.new([], layer: FakeLayer.new(false))
    category = TreeEntity.new([door, room], hidden: true)
    focused_floor = TreeEntity.new([category])
    other_floor_child = TreeEntity.new
    other_floor = TreeEntity.new([other_floor_child])
    rm_root = TreeEntity.new([focused_floor, other_floor])
    outside = TreeEntity.new
    original_path = [:existing_context]
    model = PairModel.new(
      entities: [rm_root, outside],
      paths: {
        '1.2' => [rm_root, focused_floor],
        '1.2.3.4' => [rm_root, focused_floor, category, door]
      },
      active_path: original_path,
      selection: [selected],
      inactive_hidden: true
    )
    service = SeoulSpaceVerify::ModelFocusService.new
    framed = []
    service.define_singleton_method(:frame_top_view) do |focused_model, focused_entity, instance_path|
      framed << [focused_model, focused_entity, instance_path]
    end

    result = service.focus_entities(
      model,
      visible_paths: ['1.2'], selection_paths: ['1.2.3.4'], frame_paths: ['1.2.3.4'],
      hide_others: true, active_path: :selection_parent, view: :top, zoom: :frame,
      projection: :parallel, reveal_visible_subtrees: true
    )

    assert result[:ok]
    assert_equal [rm_root, focused_floor, category], model.active_path
    assert_equal [door], model.selection
    refute rm_root.hidden?
    refute focused_floor.hidden?
    refute category.hidden?
    refute door.hidden?
    refute room.hidden?
    assert room.layer.visible?
    assert hidden_face.hidden?
    refute hidden_face_layer.visible?
    assert other_floor.hidden?
    refute other_floor_child.hidden?
    assert outside.hidden?
    assert_equal false, model.rendering_options['DrawHiddenObjects']
    assert_equal false, model.rendering_options['ROPDrawHiddenObjects']
    assert_equal false, model.rendering_options['ModelTransparency']
    assert_equal [[model, door, [rm_root, focused_floor, category, door]]], framed
    assert_nil model.active_view.zoomed

    restored = service.restore

    assert restored[:ok]
    assert restored[:restored]
    assert_equal original_path, model.active_path
    assert_equal [selected], model.selection
    assert category.hidden?
    assert door.hidden?
    assert hidden_face.hidden?
    refute hidden_face_layer.visible?
    refute room.layer.visible?
    refute other_floor.hidden?
    refute outside.hidden?
    assert_equal true, model.rendering_options['DrawHiddenObjects']
    assert_equal true, model.rendering_options['ROPDrawHiddenObjects']
    assert_equal false, model.rendering_options['ModelTransparency']
  end

  def test_top_camera_spec_uses_door_bounds_center_and_world_top_direction
    service = SeoulSpaceVerify::ModelFocusService.new

    spec = service.send(
      :top_camera_spec,
      [
        [10.0, 20.0, 2.0],
        [14.0, 26.0, 8.0]
      ],
      aspect: 2.0
    )

    assert_equal [12.0, 23.0, 5.0], spec[:target]
    assert_equal [0.0, 1.0, 0.0], spec[:up]
    assert_equal 7.5, spec[:height]
    assert_equal [12.0, 23.0, 20.0], spec[:eye]
  end

  def test_group_entity_focus_shows_only_requested_entities_and_restores
    target_a = Struct.new(:persistent_id, :hidden, :layer) do
      def hidden?
        hidden == true
      end


      def valid?
        true
      end
    end.new(11, false, FakeLayer.new)

    target_b = Struct.new(:persistent_id, :hidden, :layer) do
      def hidden?
        hidden == true
      end


      def valid?
        true
      end
    end.new(12, true, FakeLayer.new)

    other = Struct.new(:persistent_id, :hidden, :layer) do
      def hidden?
        hidden == true
      end


      def valid?
        true
      end
    end.new(13, false, FakeLayer.new)

    model = GroupEntityFocusModel.new(
      active_entities: [target_a, target_b, other],
      active_path: [:existing_context],
      selection: [],
      inactive_hidden: false,
      draw_hidden_objects: true
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    result = service.focus_entities(
      model,
      visible_paths: ['10.20'], selection_entity_ids: %w[11 12], hide_others: true,
      active_path: '10.20', view: :keep, zoom: :extents
    )

    assert result[:ok]
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal false, model.rendering_options['DrawHiddenObjects']
    assert_equal false, model.rendering_options['ROPDrawHiddenObjects']
    assert_equal false, model.rendering_options['ROPDrawHiddenGeometry']
    refute target_a.hidden?
    refute target_b.hidden?
    refute other.hidden?
    assert_equal [target_a, target_b], model.selection

    restored = service.restore

    assert restored[:ok]
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal true, model.rendering_options['DrawHiddenObjects']
    assert_equal true, model.rendering_options['ROPDrawHiddenObjects']
    assert_equal true, model.rendering_options['ROPDrawHiddenGeometry']
    refute target_a.hidden?
    assert target_b.hidden?
    refute other.hidden?
  end

  def test_group_face_selection_hides_rest_without_hiding_group_entities
    face_class = Struct.new(:persistent_id, :valid?) do
      def typename
        'Face'
      end
    end
    other_class = Struct.new(:persistent_id, :hidden) do
      def hidden?
        hidden == true
      end

      def valid?
        true
      end
    end
    original_selection = FakeEntity.new(true)
    face_a = face_class.new(11, true)
    face_b = face_class.new(12, true)
    other = other_class.new(13, false)
    model = GroupEntityFocusModel.new(
      active_entities: [face_a, face_b, other],
      active_path: [:existing_context],
      selection: [original_selection],
      inactive_hidden: false,
      draw_hidden_objects: true
    )
    action_sender = FakeActionSender.new
    service = SeoulSpaceVerify::ModelFocusService.new(action_sender: action_sender)

    result = service.focus_entities(
      model,
      visible_paths: ['10.20'], selection_entity_ids: %w[11 12], hide_others: true,
      active_path: '10.20', view: :iso, zoom: :extents, projection: :parallel
    )

    assert result[:ok]
    assert_equal ['resolved:10.20'], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal false, model.rendering_options['DrawHiddenObjects']
    assert_equal [face_a, face_b], model.selection
    refute other.hidden?
    assert_equal false, model.rendering_options['ROPDrawHiddenGeometry']
    assert_equal 1, model.active_view.zoom_extents_count
    assert_equal ['viewIso:', 10_519], action_sender.actions

    restored = service.restore

    assert restored[:ok]
    assert_equal [:existing_context], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal true, model.rendering_options['DrawHiddenObjects']
    assert_equal true, model.rendering_options['ROPDrawHiddenGeometry']
    assert_equal [original_selection], model.selection
    refute other.hidden?
  end

  def test_isometric_focus_keeps_parallel_camera_without_toggling_projection
    view = FakeView.new(perspective: false)
    model = Struct.new(:active_view).new(view)
    action_sender = FakeActionSender.new
    service = SeoulSpaceVerify::ModelFocusService.new(action_sender: action_sender)

    service.send(
      :apply_camera,
      model,
      { view: :iso, zoom: :extents, projection: :parallel },
      []
    )

    assert_equal 1, view.zoom_extents_count
    assert_equal ['viewIso:'], action_sender.actions
    assert view.invalidated
  end

  def test_missing_focus_path_does_not_leave_focus_state_active
    model = FakeModel.new(
      active_path: nil,
      selection: [],
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    refute service.focus_entities(model, visible_paths: ['missing'])[:ok]

    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal false, service.restore[:restored]
  end

  def test_focus_face_hides_rest_selects_and_frames_only_the_face
    original_selection = FakeEntity.new(true)
    face = FakeFace.new(true)
    model = FaceFocusModel.new(
      face: face,
      active_path: [:existing_context],
      selection: [original_selection],
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new
    result = service.focus_entities(
      model,
      visible_paths: ['10.20'], selection_entity_ids: ['42'], hide_others: true,
      active_path: '10.20', view: :keep, zoom: :extents
    )

    assert result[:ok]
    assert_equal ['resolved:10.20'], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal [face], model.selection
    assert_equal 1, model.active_view.zoom_extents_count
    assert_nil model.active_view.zoomed

    restored = service.restore

    assert restored[:ok]
    assert_equal [:existing_context], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal [original_selection], model.selection
  end

  def test_focus_pair_isolates_both_paths_and_restore_recovers_visibility
    selected = FakeEntity.new(true)
    target_a = TreeEntity.new
    hidden_sibling = TreeEntity.new([], hidden: true)
    branch_a = TreeEntity.new([target_a, hidden_sibling])
    target_b = TreeEntity.new
    wall_sibling_child = TreeEntity.new
    wall_sibling = TreeEntity.new([wall_sibling_child])
    wall = TreeEntity.new([target_b, wall_sibling])
    branch_b = TreeEntity.new([wall])
    root_sibling_child = TreeEntity.new([], hidden: true)
    root_sibling = TreeEntity.new([root_sibling_child])
    root = TreeEntity.new([branch_a, branch_b, root_sibling], layer: FakeLayer.new(false))
    outside = TreeEntity.new
    original_path = [:existing_context]
    model = PairModel.new(
      entities: [root, outside],
      paths: {
        '1.2.3' => [root, branch_a, target_a],
        '1.4.5.6' => [root, branch_b, wall, target_b]
      },
      active_path: original_path,
      selection: [selected],
      inactive_hidden: true
    )
    action_sender = FakeActionSender.new
    service = SeoulSpaceVerify::ModelFocusService.new(action_sender: action_sender)

    result = service.focus_entities(
      model,
      visible_paths: ['1.2.3', '1.4.5.6'], frame_paths: ['1.2.3', '1.4.5.6'],
      hide_others: true, active_path: :keep, view: :iso, zoom: :extents,
      projection: :parallel, xray: true
    )

    assert result[:ok]
    refute root.hidden?
    assert root.layer.visible?
    refute branch_a.hidden?
    refute target_a.hidden?
    refute branch_b.hidden?
    refute wall.hidden?
    refute target_b.hidden?
    assert outside.hidden?
    assert root_sibling.hidden?
    assert root_sibling_child.hidden?
    assert hidden_sibling.hidden?
    assert wall_sibling.hidden?
    refute wall_sibling_child.hidden?
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal false, model.rendering_options['DrawHiddenGeometry']
    assert_equal false, model.rendering_options['DrawHiddenObjects']
    assert_equal false, model.rendering_options['ROPDrawHiddenObjects']
    assert_equal true, model.rendering_options['ModelTransparency']
    assert_nil model.active_view.zoomed
    assert_equal 1, model.active_view.zoom_extents_count
    assert_equal ['viewIso:', 10_519], action_sender.actions
    assert model.active_view.invalidated

    restored = service.restore

    assert restored[:ok]
    assert restored[:restored]
    assert_equal original_path, model.active_path
    assert_equal [selected], model.selection
    refute outside.hidden?
    refute root_sibling.hidden?
    assert root_sibling_child.hidden?
    assert hidden_sibling.hidden?
    refute wall_sibling.hidden?
    refute wall_sibling_child.hidden?
    refute root.layer.visible?
    assert_equal true, model.rendering_options['InactiveHidden']
    assert_equal true, model.rendering_options['DrawHiddenGeometry']
    assert_equal true, model.rendering_options['DrawHiddenObjects']
    assert_equal true, model.rendering_options['ROPDrawHiddenObjects']
    assert_equal false, model.rendering_options['ModelTransparency']
  end

  def test_focus_pair_requires_two_resolvable_paths
    model = PairModel.new(
      entities: [],
      paths: {},
      active_path: nil,
      selection: [],
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    refute service.focus_entities(model, visible_paths: [])[:ok]
    refute service.focus_entities(model, visible_paths: ['one', 'missing'])[:ok]
    refute service.restore[:restored]
  end

end
