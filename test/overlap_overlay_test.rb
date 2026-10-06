# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/services/overlap_overlay'

module Sketchup
  class << self
    attr_accessor :active_model
  end
end

class OverlapOverlayTest < Minitest::Test
  class FakeOverlay
    attr_accessor :enabled
    attr_reader :geometry, :overlay_id

    def initialize
      @overlay_id = SeoulSpaceVerify::OverlapOverlay::OVERLAY_ID
      @valid = true
    end

    def update_geometry(geometry)
      @geometry = geometry
    end

    def clear
      @geometry = nil
    end

    def valid?
      @valid
    end
  end

  class FakeManager
    include Enumerable

    attr_reader :items

    def initialize(items = [])
      @items = items
    end

    def each(&block)
      @items.each(&block)
    end

    def add(overlay)
      @items << overlay
      true
    end

    def remove(overlay)
      @items.delete(overlay)
      true
    end
  end

  class FakeView
    attr_reader :invalidations

    def initialize
      @invalidations = 0
    end

    def invalidate
      @invalidations += 1
    end
  end

  FakeModel = Struct.new(:overlays, :active_view)

  def test_overlay_does_not_draw_solid_overlap_text
    source = File.read(
      File.expand_path('../seoul_space_verify/services/overlap_overlay.rb', __dir__),
      encoding: 'UTF-8'
    )

    refute_includes source, 'SOLID OVERLAP'
    refute_includes source, 'draw_text('
  end

  def test_service_registers_enables_and_clears_overlay
    overlay = FakeOverlay.new
    manager = FakeManager.new
    view = FakeView.new
    model = FakeModel.new(manager, view)
    service = SeoulSpaceVerify::OverlapOverlayService.new(-> { overlay })
    geometry = { triangles: [:triangle], lines: [:line] }

    shown = service.show(model, geometry)

    assert shown[:ok]
    assert_equal [overlay], manager.items
    assert_equal geometry, overlay.geometry
    assert_equal true, overlay.enabled
    assert_equal 1, view.invalidations

    cleared = service.clear

    assert cleared[:ok]
    assert cleared[:cleared]
    assert_nil overlay.geometry
    assert_equal false, overlay.enabled
    assert_equal 2, view.invalidations
  end

  def test_clear_disables_an_already_registered_overlay
    overlay = FakeOverlay.new
    overlay.enabled = true
    overlay.update_geometry(triangles: [:triangle])
    manager = FakeManager.new([overlay])
    view = FakeView.new
    model = FakeModel.new(manager, view)
    service = SeoulSpaceVerify::OverlapOverlayService.new
    Sketchup.active_model = model

    result = service.clear

    assert result[:ok]
    assert result[:cleared]
    assert_nil overlay.geometry
    assert_equal false, overlay.enabled
    assert_equal 1, view.invalidations
  ensure
    Sketchup.active_model = nil
  end

  def test_show_reuses_registered_overlay_and_replaces_previous_geometry
    overlay = FakeOverlay.new
    manager = FakeManager.new
    view = FakeView.new
    model = FakeModel.new(manager, view)
    service = SeoulSpaceVerify::OverlapOverlayService.new(-> { overlay })

    service.show(model, triangles: [:first])
    result = service.show(model, triangles: [:second])

    assert result[:ok]
    assert_equal [overlay], manager.items
    assert_equal({ triangles: [:second] }, overlay.geometry)
    assert_equal true, overlay.enabled
    assert_equal 2, view.invalidations
  end
end
