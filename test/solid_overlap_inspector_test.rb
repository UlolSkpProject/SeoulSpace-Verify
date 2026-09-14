# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/solid_overlap_inspector'

class SolidOverlapInspectorTest < Minitest::Test
  Point = Struct.new(:x, :y, :z) do
    def transform(transformation)
      transformation.call(self)
    end
  end

  class Bounds
    def initialize(minimum, maximum)
      @minimum = minimum
      @maximum = maximum
    end

    def corner(index)
      Point.new(
        (index & 1).zero? ? @minimum.x : @maximum.x,
        (index & 2).zero? ? @minimum.y : @maximum.y,
        (index & 4).zero? ? @minimum.z : @maximum.z
      )
    end
  end

  Definition = Struct.new(:bounds)
  Group = Struct.new(:definition)

  class BooleanResult
    attr_reader :volume

    def initialize(volume, manifold: true)
      @volume = volume
      @manifold = manifold
    end

    def manifold?
      @manifold
    end
  end

  class BooleanCopy
    attr_reader :unique_called

    def initialize(result = nil)
      @result = result
      @unique_called = false
    end

    def make_unique
      @unique_called = true
    end

    def intersect(_other)
      @result
    end
  end

  class TargetEntities
    attr_reader :instances

    def initialize(result)
      @result = result
      @instances = []
    end

    def add_instance(_definition, _transformation)
      copy = BooleanCopy.new(@instances.empty? ? @result : nil)
      @instances << copy
      copy
    end
  end

  class Model
    attr_reader :operations

    def initialize
      @operations = []
    end

    def start_operation(name, disable_ui)
      @operations << [:start, name, disable_ui]
    end

    def abort_operation
      @operations << [:abort]
    end
  end

  def test_bounding_box_phase_keeps_only_pairs_with_positive_3d_extent
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new
    identity = ->(point) { point }
    first = context([0, 0, 0], [2, 2, 2], identity)
    overlapping = context([1, 1, 1], [3, 3, 3], identity)
    touching = context([2, 0, 0], [4, 2, 2], identity)

    pairs = inspector.candidate_pairs([first, overlapping, touching])

    assert_includes pairs, [first, overlapping]
    assert_includes pairs, [overlapping, touching]
    refute_includes pairs, [first, touching]
  end

  def test_boolean_intersection_uses_disposable_copies_and_aborts_operation
    model = Model.new
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(-> { model })
    target = TargetEntities.new(BooleanResult.new(2.0))
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    assert result[:overlap]
    assert_in_delta 2.0 * (25.4**3), result[:volume_mm3]
    assert target.instances.all?(&:unique_called)
    assert_equal [
      [:start, 'Check Modeling Solid Overlap', true],
      [:abort]
    ], model.operations
  end

  def test_negative_volume_from_non_manifold_result_is_not_overlap
    model = Model.new
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(-> { model })
    target = TargetEntities.new(BooleanResult.new(-1.0, manifold: false))
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    refute result[:overlap]
    assert_equal 0.0, result[:volume_in3]
    assert_equal 0.0, result[:volume_mm3]
  end

  def test_positive_volume_from_non_manifold_result_is_not_overlap
    model = Model.new
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(-> { model })
    target = TargetEntities.new(BooleanResult.new(2.0, manifold: false))
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    refute result[:overlap]
  end

  private

  def context(minimum, maximum, transformation)
    {
      group: Group.new(
        Definition.new(
          Bounds.new(Point.new(*minimum), Point.new(*maximum))
        )
      ),
      leaf: true,
      solid: true,
      transformation: transformation
    }
  end
end
