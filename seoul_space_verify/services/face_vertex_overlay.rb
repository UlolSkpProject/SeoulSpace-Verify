# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  FACE_VERTEX_OVERLAY_BASE = defined?(Sketchup::Overlay) ? Sketchup::Overlay : Object

  class FaceVertexOverlay < FACE_VERTEX_OVERLAY_BASE
    OVERLAY_ID = 'ulol.seoul_space_verify.face_vertices'.freeze
    OVERLAY_NAME = 'Seoul Space Verify - Face Vertices'.freeze

    attr_reader :points

    def initialize
      if defined?(Sketchup::Overlay)
        super(
          OVERLAY_ID,
          OVERLAY_NAME,
          description: '앞면 재질이 누락된 Face의 Vertex를 표시합니다.'
        )
      else
        super()
      end
      clear
    end

    def update_points(points)
      @points = Array(points)
      @extents = build_extents(@points)
      self
    end

    def clear
      @points = []
      @extents = empty_extents
      self
    end

    def draw(view)
      return if @points.empty?

      marker_color = color(255, 230, 40, 255)
      view.drawing_color = marker_color
      view.draw_points(@points, 10, 3, marker_color)
    rescue StandardError => e
      puts '[SeoulSpace Verify] Face Vertex Overlay Draw Warning'
      puts "Message: #{e.class}: #{e.message}"
      nil
    end

    def getExtents
      @extents || empty_extents
    end

    def start(*_args); end

    def stop(*_args); end

    private

    def build_extents(points)
      extents = empty_extents
      points.each { |point| extents.add(point) } if extents&.respond_to?(:add)
      extents
    end

    def empty_extents
      defined?(Geom::BoundingBox) ? Geom::BoundingBox.new : nil
    end

    def color(red, green, blue, alpha)
      return Sketchup::Color.new(red, green, blue, alpha) if defined?(Sketchup::Color)

      [red, green, blue, alpha]
    end
  end

  class FaceVertexOverlayService
    COORDINATE_TOLERANCE = 1.0e-7

    def initialize(overlay_factory = nil)
      @overlay_factory = overlay_factory || -> { FaceVertexOverlay.new }
    end

    def show(model, entities)
      return error('현재 SketchUp 버전에서 3D Overlay를 사용할 수 없습니다.') unless model&.respond_to?(:overlays)

      points = face_vertex_points(entities)
      return error('표시할 Face Vertex가 없습니다.') if points.empty?

      overlay = overlay_for(model, points)
      return error('Face Vertex Overlay를 등록하지 못했습니다.') unless overlay

      overlay.enabled = true
      invalidate(model)
      { ok: true, vertex_overlay: true, point_count: points.length }
    rescue StandardError => e
      error("Face Vertex Overlay 표시 중 오류가 발생했습니다: #{e.message}")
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
      error("Face Vertex Overlay 해제 중 오류가 발생했습니다: #{e.message}")
    end

    private

    def face_vertex_points(entities)
      seen = {}
      Array(entities).each_with_object([]) do |entity, points|
        next unless face?(entity) && entity.respond_to?(:vertices)

        Array(entity.vertices).each do |vertex|
          next unless vertex.respond_to?(:position)

          # Faces are selected after their owner instance has been opened as the
          # active edit context. SketchUp then returns vertex positions in model
          # coordinates, so applying Model#edit_transform would transform them
          # a second time and displace the overlay.
          point = vertex.position
          next unless point

          key = point_key(point)
          next if seen[key]

          seen[key] = true
          points << point
        end
      end
    end

    def face?(entity)
      entity.respond_to?(:typename) && entity.typename.to_s == 'Face'
    end

    def point_key(point)
      [point.x, point.y, point.z].map do |coordinate|
        (coordinate.to_f / COORDINATE_TOLERANCE).round
      end
    end

    def overlay_for(model, points)
      if @model && !@model.equal?(model)
        clear
        @overlay = nil
      end
      @model = model

      if reusable?(@overlay)
        @overlay.update_points(points)
        return @overlay
      end

      manager = model.overlays
      existing = registered_overlay(model)
      if existing&.respond_to?(:update_points)
        existing.update_points(points)
        @overlay = existing
        return @overlay
      end

      manager.remove(existing) if existing
      candidate = @overlay_factory.call
      candidate.update_points(points)
      return nil unless manager.add(candidate)

      @overlay = candidate
    end

    def registered_overlay(model)
      return nil unless model&.respond_to?(:overlays)

      model.overlays.find do |candidate|
        candidate.respond_to?(:overlay_id) && candidate.overlay_id == FaceVertexOverlay::OVERLAY_ID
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
      { ok: false, vertex_overlay: false, message: message }
    end
  end
end
