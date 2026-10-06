# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/services/camera_controller'

unless defined?(Geom)
  module Geom
    class Point3d
      attr_reader :x, :y, :z

      def initialize(x, y, z)
        @x = x.to_f
        @y = y.to_f
        @z = z.to_f
      end
    end

    class Vector3d < Point3d
    end
  end
end

class CameraControllerTest < Minitest::Test
  class FakeCamera
    attr_accessor :perspective, :height, :aspect_ratio
    attr_reader :eye, :target, :up, :fov

    def initialize(eye:, target:, up:, perspective:, fov: 35.0, height: 10.0, aspect_ratio: 0.0)
      @eye = point(eye)
      @target = point(target)
      @up = vector(up)
      @perspective = perspective
      @fov = fov
      @height = height
      @aspect_ratio = aspect_ratio
    end

    def perspective?
      @perspective == true
    end

    def set(eye, target, up)
      @eye = eye
      @target = target
      @up = up
    end

    def xaxis
      y = coordinates(yaxis)
      z = coordinates(zaxis)
      vector(
        [
          y[1] * z[2] - y[2] * z[1],
          y[2] * z[0] - y[0] * z[2],
          y[0] * z[1] - y[1] * z[0]
        ]
      )
    end

    def yaxis
      vector(normalize(coordinates(@up)))
    end

    def zaxis
      vector(normalize(subtract(coordinates(@eye), coordinates(@target))))
    end

    def copy
      self.class.new(
        eye: coordinates(@eye),
        target: coordinates(@target),
        up: coordinates(@up),
        perspective: perspective?,
        fov: @fov,
        height: @height,
        aspect_ratio: @aspect_ratio
      )
    end

    private

    def point(values)
      coordinates = coordinates(values)
      Geom::Point3d.new(*coordinates)
    end

    def vector(values)
      coordinates = coordinates(values)
      Geom::Vector3d.new(*coordinates)
    end

    def coordinates(value)
      return [value.x.to_f, value.y.to_f, value.z.to_f] if value.respond_to?(:x)

      Array(value).map(&:to_f)
    end

    def subtract(first, second)
      [first[0] - second[0], first[1] - second[1], first[2] - second[2]]
    end

    def normalize(values)
      length = Math.sqrt(values.sum { |value| value * value })
      values.map { |value| value / length }
    end
  end

  class FakeView
    attr_accessor :camera
    attr_reader :zoomed, :zoom_extents_count, :invalidate_count

    def initialize(camera)
      @camera = camera
      @zoom_extents_count = 0
      @invalidate_count = 0
    end

    def zoom(target)
      @zoomed = target
    end

    def zoom_extents
      @zoom_extents_count += 1
    end

    def invalidate
      @invalidate_count += 1
    end

    def vpwidth
      1600
    end

    def vpheight
      900
    end
  end

  class FakeModel
    attr_reader :active_view, :selection

    def initialize(camera)
      @active_view = FakeView.new(camera)
      @selection = []
    end

    def valid?
      true
    end
  end

  def test_apply_uses_parallel_working_camera_and_restore_recovers_original
    original = camera(perspective: true)
    model = FakeModel.new(original)
    controller = controller

    result = controller.apply(model)

    assert result[:ok]
    assert result[:projection_changed]
    refute_same original, model.active_view.camera
    refute model.active_view.camera.perspective?

    restored = controller.restore

    assert restored[:ok]
    assert restored[:restored]
    assert_same original, model.active_view.camera
    assert model.active_view.camera.perspective?
  end

  def test_same_model_reuses_working_camera_and_skips_matching_orientation
    model = FakeModel.new(camera(perspective: true))
    controller = controller

    first = controller.apply(model, orientation: :top)
    working_camera = model.active_view.camera
    second = controller.apply(model, orientation: :top)

    assert first[:orientation_changed]
    refute second[:orientation_changed]
    assert_same working_camera, model.active_view.camera
  end

  def test_model_change_restores_previous_model_before_starting_new_focus
    original_a = camera(perspective: true)
    original_b = camera(perspective: false)
    model_a = FakeModel.new(original_a)
    model_b = FakeModel.new(original_b)
    controller = controller

    controller.apply(model_a, orientation: :top)
    controller.apply(model_b, orientation: :iso)

    assert_same original_a, model_a.active_view.camera
    refute_same original_b, model_b.active_view.camera

    controller.restore

    assert_same original_b, model_b.active_view.camera
  end

  def test_iso_orientation_matches_controller_basis
    model = FakeModel.new(camera(perspective: false))
    controller = controller

    result = controller.apply(model, orientation: :iso)

    assert result[:ok]
    assert result[:orientation_changed]
    expected = SeoulSpaceVerify::CameraController::ORIENTATION_BASES.fetch(:iso)
    assert_vector expected.fetch(:zaxis), model.active_view.camera.zaxis
    assert_vector expected.fetch(:up), model.active_view.camera.yaxis
  end

  def test_bounds_zoom_enforces_minimum_parallel_frame_height
    model = FakeModel.new(camera(perspective: false))
    controller = controller
    bounds = {
      min: [1.0, 1.0, 1.0],
      max: [1.0, 1.0, 1.0]
    }

    result = controller.apply(model, zoom: :bounds, target: bounds)

    assert result[:ok]
    assert result[:zoom_applied]
    expected = SeoulSpaceVerify::CameraController::MIN_FRAME_SIZE *
               SeoulSpaceVerify::CameraController::DEFAULT_MARGIN
    assert_in_delta expected, model.active_view.camera.height, 1.0e-12
  end

  private

  def controller
    SeoulSpaceVerify::CameraController.new(camera_factory: ->(source) { source.copy })
  end

  def camera(perspective:)
    FakeCamera.new(
      eye: [10.0, 10.0, 10.0],
      target: [0.0, 0.0, 0.0],
      up: [0.0, 0.0, 1.0],
      perspective: perspective
    )
  end

  def assert_vector(expected, actual)
    coordinates = [actual.x, actual.y, actual.z]
    expected.zip(coordinates).each do |expected_value, actual_value|
      assert_in_delta expected_value, actual_value, 1.0e-12
    end
  end
end
