# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/services/face_vertex_overlay'

module Sketchup
  class << self
    attr_accessor :active_model
  end
end

class FaceVertexOverlayTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Transformation = Struct.new(:offset)
  Vertex = Struct.new(:position)
  Face = Struct.new(:vertices) do
    def typename
      'Face'
    end
  end

  class FakeOverlay
    attr_accessor :enabled
    attr_reader :overlay_id, :points

    def initialize
      @overlay_id = SeoulSpaceVerify::FaceVertexOverlay::OVERLAY_ID
    end

    def update_points(points)
      @points = points
    end

    def clear
      @points = []
    end

    def valid?
      true
    end
  end

  class FakeManager
    include Enumerable

    attr_reader :items, :points_when_added

    def initialize
      @items = []
    end

    def each(&block)
      @items.each(&block)
    end

    def add(overlay)
      @points_when_added = overlay.points.dup
      @items << overlay
      true
    end

    def remove(overlay)
      @items.delete(overlay)
      true
    end
  end

  class FakeView
    attr_reader :invalidations, :drawn_points
    attr_accessor :drawing_color

    def initialize
      @invalidations = 0
    end

    def invalidate
      @invalidations += 1
    end

    def draw_points(points, size, style, color)
      @drawn_points = [points, size, style, color]
    end
  end

  FakeModel = Struct.new(:overlays, :active_view, :edit_transform)

  def test_service_uses_active_context_world_positions_and_deduplicates_before_registration
    shared = Point.new(1.0, 0.0, 0.0)
    first = Face.new([
      Vertex.new(Point.new(0.0, 0.0, 0.0)),
      Vertex.new(shared),
      Vertex.new(Point.new(0.0, 1.0, 0.0))
    ])
    second = Face.new([
      Vertex.new(shared),
      Vertex.new(Point.new(1.0, 1.0, 0.0)),
      Vertex.new(Point.new(0.0, 1.0, 0.0))
    ])
    overlay = FakeOverlay.new
    manager = FakeManager.new
    view = FakeView.new
    model = FakeModel.new(manager, view, Transformation.new([10.0, 20.0, 30.0]))
    service = SeoulSpaceVerify::FaceVertexOverlayService.new(-> { overlay })

    result = service.show(model, [first, second])

    assert result[:ok]
    assert_equal 4, result[:point_count]
    assert_equal [overlay], manager.items
    assert_equal overlay.points, manager.points_when_added
    assert_equal [
      [0.0, 0.0, 0.0],
      [1.0, 0.0, 0.0],
      [0.0, 1.0, 0.0],
      [1.0, 1.0, 0.0]
    ], overlay.points.map { |point| [point.x, point.y, point.z] }
    assert overlay.enabled
    assert_equal 1, view.invalidations

    cleared = service.clear

    assert cleared[:ok]
    assert_empty overlay.points
    refute overlay.enabled
    assert_equal 2, view.invalidations
  end

  def test_overlay_draws_points_only
    overlay = SeoulSpaceVerify::FaceVertexOverlay.new
    points = [Point.new(1.0, 2.0, 3.0)]
    view = FakeView.new
    overlay.update_points(points)

    overlay.draw(view)

    assert_equal points, view.drawn_points[0]
    assert_equal 10, view.drawn_points[1]
    assert_equal 3, view.drawn_points[2]
  end
end
