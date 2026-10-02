# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  module NativeBridge
    NATIVE_EXTENSION_PATH = File.join(
      __dir__,
      'native',
      'seoulspace_verify_native.so'
    ).freeze

    module_function

    def call
      model = Sketchup.active_model
      selection = model ? model.selection.to_a : []

      unless selection.length == 1
        puts 'Solid Group 또는 Component를 하나만 선택하세요.'
        return
      end

      solid = selection.first
      unless solid?(solid)
        puts '선택한 Entity는 Solid가 아닙니다.'
        return
      end

      require NATIVE_EXTENSION_PATH
      puts SeoulSpaceVerify::Native.vertices_to_string(
        vertex_coordinates(solid, model)
      )
    rescue LoadError, StandardError => e
      puts "Native 호출 실패: #{e.message}"
    end

    def solid?(entity)
      return false unless %w[Group ComponentInstance].include?(entity.typename.to_s)

      definition = entity.definition if entity.respond_to?(:definition)
      return definition.manifold? if definition&.respond_to?(:manifold?)

      entity.respond_to?(:manifold?) && entity.manifold?
    rescue StandardError
      false
    end

    def vertex_coordinates(entity, model)
      entities = if entity.typename.to_s == 'ComponentInstance'
                   entity.definition.entities
                 else
                   entity.entities
                 end
      transform = model.edit_transform * entity.transformation

      entities.grep(Sketchup::Edge)
              .flat_map(&:vertices)
              .uniq
              .map do |vertex|
        point = vertex.position.transform(transform)
        [point.x.to_f, point.y.to_f, point.z.to_f]
      end
    end
  end
end
