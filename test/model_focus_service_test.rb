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
    assert_equal true, model.rendering_options['InactiveHidden']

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
end
