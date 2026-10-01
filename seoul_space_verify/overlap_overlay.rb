# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  SKETCHUP_OVERLAY_AVAILABLE = defined?(Sketchup::Overlay) ? true : false
  OverlapOverlayBase = SKETCHUP_OVERLAY_AVAILABLE ? Sketchup::Overlay : Object

  class OverlapOverlay < OverlapOverlayBase
    OVERLAY_ID = 'ulol.seoul_space_verify.solid_overlap'.freeze
    OVERLAY_NAME = 'Seoul Space Verify - Solid Overlap'.freeze

    attr_reader :geometry

    def initialize
      if SKETCHUP_OVERLAY_AVAILABLE
        super(
          OVERLAY_ID,
          OVERLAY_NAME,
          description: '선택한 Solid Entity의 겹치는 체적을 표시합니다.'
        )
      else
        super()
      end
      clear
    end

    def update_geometry(geometry)
      @geometry = geometry
      @triangles = Array(geometry&.fetch(:triangles, nil))
      @lines = Array(geometry&.fetch(:lines, nil))
      @vertices = unique_points(@lines.empty? ? @triangles : @lines)
      @center = geometry_center(geometry)
      @extents = build_extents(geometry)
      self
    end

    def clear
      @geometry = nil
      @triangles = []
      @lines = []
      @vertices = []
      @center = nil
      @extents = empty_extents
      self
    end

    def draw(view)
      return if @triangles.empty?

      view.drawing_color = color(255, 55, 35, 96)
      view.draw(GL_TRIANGLES, @triangles)

      unless @lines.empty?
        view.line_stipple = '' if view.respond_to?(:line_stipple=)
        view.line_width = 3 if view.respond_to?(:line_width=)
        view.drawing_color = color(255, 35, 20, 255)
        view.draw(GL_LINES, @lines)
      end

      draw_markers(view)
    rescue StandardError
      nil
    end

    def getExtents
      @extents || empty_extents
    end

    def start(*_args); end

    def stop(*_args); end

    private

    def draw_markers(view)
      view.drawing_color = color(255, 230, 40, 255)
      view.draw_points(@vertices, 8, 3, color(255, 230, 40, 255)) unless @vertices.empty?
      return unless @center

      size = view.pixels_to_model(14, @center).to_f
      crosshair = [
        point(@center.x - size, @center.y, @center.z),
        point(@center.x + size, @center.y, @center.z),
        point(@center.x, @center.y - size, @center.z),
        point(@center.x, @center.y + size, @center.z),
        point(@center.x, @center.y, @center.z - size),
        point(@center.x, @center.y, @center.z + size)
      ]
      view.line_width = 4 if view.respond_to?(:line_width=)
      view.draw(GL_LINES, crosshair)
      view.draw_text(
        @center,
        'SOLID OVERLAP',
        color: color(255, 230, 40, 255),
        size: 12,
        bold: true
      ) if view.respond_to?(:draw_text)
    end

    def unique_points(points)
      seen = {}
      Array(points).each_with_object([]) do |candidate, unique|
        key = [candidate.x.to_f, candidate.y.to_f, candidate.z.to_f]
        next if seen[key]

        seen[key] = true
        unique << candidate
      end
    end

    def geometry_center(geometry)
      bounds = geometry&.fetch(:bounds, nil)
      minimum = bounds&.fetch(:min, nil)
      maximum = bounds&.fetch(:max, nil)
      return nil unless minimum&.length == 3 && maximum&.length == 3

      point(*3.times.map { |axis| (minimum[axis].to_f + maximum[axis].to_f) / 2.0 })
    end

    def build_extents(geometry)
      bounds = geometry&.fetch(:bounds, nil)
      minimum = bounds&.fetch(:min, nil)
      maximum = bounds&.fetch(:max, nil)
      return empty_extents unless minimum&.length == 3 && maximum&.length == 3

      extents = empty_extents
      extents.add(point(*minimum))
      extents.add(point(*maximum))
      extents
    end

    def empty_extents
      defined?(Geom::BoundingBox) ? Geom::BoundingBox.new : nil
    end

    def point(x, y, z)
      return Geom::Point3d.new(x, y, z) if defined?(Geom::Point3d)

      Struct.new(:x, :y, :z).new(x, y, z)
    end

    def color(red, green, blue, alpha)
      return Sketchup::Color.new(red, green, blue, alpha) if defined?(Sketchup::Color)

      [red, green, blue, alpha]
    end
  end

  class OverlapOverlayService
    def initialize(overlay_factory = nil)
      @overlay_factory = overlay_factory || -> { OverlapOverlay.new }
    end

    def show(model, geometry)
      return error('표시할 겹침 형상이 없습니다.') unless geometry
      return error('현재 SketchUp 버전에서 3D Overlay를 사용할 수 없습니다.') unless model&.respond_to?(:overlays)

      overlay = overlay_for(model)
      return error('Solid 겹침 Overlay를 등록하지 못했습니다.') unless overlay

      overlay.update_geometry(geometry)
      overlay.enabled = true
      invalidate(model)
      { ok: true, overlay: true }
    rescue StandardError => e
      error("Solid 겹침 Overlay 표시 중 오류가 발생했습니다: #{e.message}")
    end

    def clear
      model = @model || active_model
      overlay = @overlay || registered_overlay(model)
      return { ok: true, cleared: false } unless overlay

      overlay.clear if overlay.respond_to?(:clear)
      overlay.enabled = false if overlay.respond_to?(:enabled=)
      @model ||= model
      @overlay ||= overlay
      invalidate(model)
      { ok: true, cleared: true }
    rescue StandardError => e
      error("Solid 겹침 Overlay 해제 중 오류가 발생했습니다: #{e.message}")
    end

    private

    def overlay_for(model)
      if @model && !@model.equal?(model)
        clear
        @overlay = nil
      end
      @model = model

      return @overlay if reusable?(@overlay)

      manager = model.overlays
      existing = registered_overlay(model)
      if existing&.respond_to?(:update_geometry)
        @overlay = existing
        return @overlay
      end

      manager.remove(existing) if existing
      candidate = @overlay_factory.call
      return nil unless manager.add(candidate)

      @overlay = candidate
    end

    def registered_overlay(model)
      return nil unless model&.respond_to?(:overlays)

      model.overlays.find do |candidate|
        candidate.respond_to?(:overlay_id) && candidate.overlay_id == OverlapOverlay::OVERLAY_ID
      end
    end

    def active_model
      Sketchup.active_model if defined?(Sketchup) && Sketchup.respond_to?(:active_model)
    rescue StandardError
      nil
    end

    def reusable?(overlay)
      return false unless overlay
      return overlay.valid? if overlay.respond_to?(:valid?)

      true
    rescue StandardError
      false
    end

    def invalidate(model)
      view = model&.active_view
      view.invalidate if view&.respond_to?(:invalidate)
    end

    def error(message)
      { ok: false, overlay: false, message: message }
    end
  end
end
