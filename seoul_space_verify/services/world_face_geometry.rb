# frozen_string_literal: true

module SeoulSpaceVerify
  module WorldFaceGeometry
    NORMAL_EPSILON_SQUARED = 1.0e-24

    module_function

    def normal(points, reference_normal: nil)
      points = Array(points)
      anchor = points.first
      return nil unless anchor

      best_cross = nil
      best_length_squared = 0.0
      (1...(points.length - 1)).each do |first_index|
        first_vector = subtract(points[first_index], anchor)
        ((first_index + 1)...points.length).each do |second_index|
          second_vector = subtract(points[second_index], anchor)
          cross = cross_product(first_vector, second_vector)
          length_squared = dot_product(cross, cross)
          next unless length_squared > best_length_squared

          best_cross = cross
          best_length_squared = length_squared
        end
      end
      return nil unless best_cross && best_length_squared > NORMAL_EPSILON_SQUARED

      length = Math.sqrt(best_length_squared)
      normal = best_cross.map { |value| value / length }
      if reference_normal && dot_product(normal, reference_normal).negative?
        normal = normal.map { |value| -value }
      end
      normal
    end

    def subtract(first, second)
      3.times.map { |axis| first[axis] - second[axis] }
    end
    private_class_method :subtract

    def cross_product(first, second)
      [
        (first[1] * second[2]) - (first[2] * second[1]),
        (first[2] * second[0]) - (first[0] * second[2]),
        (first[0] * second[1]) - (first[1] * second[0])
      ]
    end
    private_class_method :cross_product

    def dot_product(first, second)
      (first[0] * second[0]) + (first[1] * second[1]) + (first[2] * second[2])
    end
    private_class_method :dot_product
  end
end
