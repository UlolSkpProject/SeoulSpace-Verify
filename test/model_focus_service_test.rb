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
    FakeVector = Struct.new(:x, :y, :z)
    FakeCamera = Struct.new(:perspective, :xaxis, :yaxis, :zaxis) do
      def perspective?
        perspective == true
      end
    end

    attr_reader :zoomed, :invalidated, :zoom_extents_count, :events
    attr_accessor :camera

    def initialize(perspective: true, events: nil)
      @events = events || []
      @camera = FakeCamera.new(
        perspective,
        FakeVector.new(1.0, 0.0, 0.0),
        FakeVector.new(0.0, 1.0, 0.0),
        FakeVector.new(0.0, 0.0, 1.0)
      )
      @zoom_extents_count = 0
    end

    def zoom(entities)
      @zoomed = entities
      @events << [:zoom, entities]
    end

    def zoom_extents
      @zoom_extents_count += 1
      @events << [:zoom_extents]
    end

    def camera=(camera)
      @camera = camera
      @events << [:camera, camera]
    end

    def invalidate
      @invalidated = true
      @events << [:invalidate]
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

    def initialize(events = nil)
      @actions = []
      @events = events
    end

    def send_action(action)
      @actions << action
      @events << [:action, action] if @events
      true
    end
  end

  class PairModel < FakeModel
    attr_reader :entities, :active_view

    def initialize(entities:, paths:, view_events: nil, **options)
      super(**options)
      @entities = entities
      @paths = paths
      @active_view = FakeView.new(events: view_events)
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

  class FramedCamera
    attr_accessor :height
    attr_reader :spec

    def initialize(spec)
      @spec = spec
    end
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
    camera_events = []
    model = PairModel.new(
      entities: [rm_root, outside],
      paths: {
        '1.2' => [rm_root, focused_floor],
        '1.2.3.4' => [rm_root, focused_floor, category, door]
      },
      view_events: camera_events,
      active_path: original_path,
      selection: [selected],
      inactive_hidden: true
    )
    action_sender = FakeActionSender.new(camera_events)
    service = SeoulSpaceVerify::ModelFocusService.new(action_sender: action_sender)

    result = service.focus_entities(
      model,
      visible_paths: ['1.2'], selection_paths: ['1.2.3.4'],
      hide_others: true, active_path: :selection_parent, view: :top, zoom: :selection,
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
    assert_equal door, model.active_view.zoomed
    assert_equal 0, model.active_view.zoom_extents_count
    assert_equal [
      [:action, 'viewTop:'],
      [:action, 10_519],
      [:zoom, door],
      [:invalidate]
    ], camera_events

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
      [],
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
      visible_paths: ['1.2.3', '1.4.5.6'], hide_others: true,
      active_path: :keep, view: :iso, zoom: :overlap,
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
    assert_equal 0, model.active_view.zoom_extents_count
    assert_empty action_sender.actions
    refute model.active_view.invalidated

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

  def test_frame_overlap_uses_world_geometry_bounds_after_iso_and_parallel_actions
    camera_events = []
    model = PairModel.new(
      entities: [],
      paths: {},
      view_events: camera_events,
      active_path: nil,
      selection: [],
      inactive_hidden: false
    )
    point = Struct.new(:x, :y, :z)
    geometry = {
      triangles: [
        point.new(10.0, 20.0, 30.0),
        point.new(14.0, 20.0, 30.0),
        point.new(10.0, 26.0, 38.0)
      ],
      lines: []
    }
    action_sender = FakeActionSender.new(camera_events)
    service = SeoulSpaceVerify::ModelFocusService.new(
      action_sender: action_sender,
      camera_factory: ->(spec) { FramedCamera.new(spec) }
    )

    result = service.frame_overlap(model, geometry)

    assert result[:ok]
    camera = model.active_view.camera
    assert_equal [12.0, 23.0, 34.0], camera.spec[:target]
    offset = camera.spec[:eye].zip(camera.spec[:target]).map { |eye, target| eye - target }
    length = Math.sqrt(offset.sum { |value| value * value })
    normalized = offset.map { |value| value / length }
    SeoulSpaceVerify::ModelFocusService::ISO_Z_AXIS.zip(normalized).each do |expected, actual|
      assert_in_delta expected, actual, 1.0e-12
    end
    SeoulSpaceVerify::ModelFocusService::ISO_Y_AXIS.zip(camera.spec[:up]).each do |expected, actual|
      assert_in_delta expected, actual, 1.0e-12
    end
    assert_in_delta 13.26806944007555, camera.height, 1.0e-9
    assert_equal [:action, 'viewIso:'], camera_events[0]
    assert_equal [:action, 10_519], camera_events[1]
    assert_equal :camera, camera_events[2][0]
    assert_equal [:invalidate], camera_events[3]
  end

  def test_overlap_bounds_camera_spec_enforces_minimum_frame_height
    camera = FakeView::FakeCamera.new(
      false,
      FakeView::FakeVector.new(1.0, 0.0, 0.0),
      FakeView::FakeVector.new(0.0, 1.0, 0.0),
      FakeView::FakeVector.new(0.0, 0.0, 1.0)
    )
    service = SeoulSpaceVerify::ModelFocusService.new
    spec = service.send(
      :bounds_camera_spec,
      { min: [1.0, 1.0, 1.0], max: [1.0, 1.0, 1.0] },
      camera,
      aspect: 1.0
    )

    assert_in_delta SeoulSpaceVerify::ModelFocusService::MIN_CAMERA_DISTANCE *
                    SeoulSpaceVerify::ModelFocusService::CAMERA_FRAME_MARGIN,
                    spec[:height],
                    1.0e-12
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
