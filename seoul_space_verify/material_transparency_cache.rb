# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  class MaterialTransparencyCache
    def initialize
      @cache = {}
    end

    def transparent?(material)
      return false unless material

      key = entity_identifier(material)
      return @cache[key] if @cache.key?(key)

      @cache[key] = material_alpha?(material) || texture_alpha?(material)
    rescue StandardError
      @cache[key] = false if key
      false
    end

    private

    def material_alpha?(material)
      return true if material.respond_to?(:use_alpha?) && material.use_alpha?

      material.respond_to?(:alpha) && material.alpha.to_f < 1.0
    end

    def texture_alpha?(material)
      return false unless material.respond_to?(:texture)

      texture = material.texture
      return false unless texture && texture.respond_to?(:image_rep)

      image = texture.image_rep
      return false unless image && image.bits_per_pixel.to_i == 32

      image_contains_transparency?(image)
    rescue StandardError
      false
    end

    def image_contains_transparency?(image)
      width = image.width.to_i
      height = image.height.to_i
      return false unless width.positive? && height.positive?

      data = image.data
      return false unless data.respond_to?(:getbyte)

      row_stride = (width * 4) + image.row_padding.to_i
      height.times do |row|
        width.times do |column|
          alpha = data.getbyte((row * row_stride) + (column * 4) + 3)
          return true if alpha && alpha < 255
        end
      end

      false
    end

    def entity_identifier(entity)
      return entity.persistent_id if entity.respond_to?(:persistent_id)
      return entity.entityID if entity.respond_to?(:entityID)

      entity.object_id
    end
  end
end
