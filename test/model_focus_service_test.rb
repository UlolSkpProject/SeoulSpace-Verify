# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/model_focus_service'

class ModelFocusServiceTest < Minitest::Test
  FakeEntity = Struct.new(:valid?)

  class FakeSelection < Array
    def add(entities)
      concat(Array(entities))
    end
  end

  class FakeModel
    attr_reader :selection, :rendering_options, :requested_paths

    def initialize(active_path:, selection:, inactive_hidden:)
      @active_path = active_path
      @selection = FakeSelection.new(selection)
      @rendering_options = { 'InactiveHidden' => inactive_hidden }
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
    attr_reader :entities, :layer

    def initialize(children = [], hidden: false, layer: FakeLayer.new)
      @entities = children
      @hidden = hidden
      @layer = layer
    end

    def hidden?
      @hidden
    end

    def valid?
      true
    end
  end

  class FakeView
    attr_reader :zoomed, :invalidated

    def zoom(entities)
      @zoomed = entities
    end

    def invalidate
      @invalidated = true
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

    assert service.focus(model, '10.20')[:ok]
    assert_equal ['resolved:10.20'], model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']

    assert service.focus(model, '10.30')[:ok]
    assert_equal ['resolved:10.30'], model.active_path

    result = service.restore

    assert result[:ok]
    assert result[:restored]
    assert_equal original_path, model.active_path
    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal [selected], model.selection
  end

  def test_missing_focus_path_does_not_leave_focus_state_active
    model = FakeModel.new(
      active_path: nil,
      selection: [],
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    refute service.focus(model, 'missing')[:ok]

    assert_equal false, model.rendering_options['InactiveHidden']
    assert_equal false, service.restore[:restored]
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
      inactive_hidden: false
    )
    service = SeoulSpaceVerify::ModelFocusService.new

    result = service.focus_pair(model, ['1.2.3', '1.4.5.6'])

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
    assert_equal false, model.rendering_options['DrawHiddenGeometry']
    assert_equal false, model.rendering_options['DrawHiddenObjects']
    assert_equal [target_a, target_b], model.active_view.zoomed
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
    assert_equal true, model.rendering_options['DrawHiddenGeometry']
    assert_equal true, model.rendering_options['DrawHiddenObjects']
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

    refute service.focus_pair(model, ['one'])[:ok]
    refute service.focus_pair(model, ['one', 'missing'])[:ok]
    refute service.restore[:restored]
  end
end
