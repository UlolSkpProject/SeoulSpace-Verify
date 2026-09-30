# frozen_string_literal: true
# encoding: UTF-8

require_relative 'material_transparency_cache'

module SeoulSpaceVerify
  class ModelingMaterialService
    def remove_edge_materials(root)
      seen_definitions = {}
      remove_edge_materials_from_group(root) +
        remove_edge_materials_from_component_definitions(root, seen_definitions)
    end

    def remove_back_material(root, entity_id)
      face = find_entity(root, entity_id)
      remove_back_material_entity(face)
    end

    def remove_back_material_entity(face)
      return 0 unless face && entity_type(face) == 'Face' && back_material?(face)

      face.back_material = nil
      1
    end

    def remove_unnecessary_back_materials(root)
      remove_unnecessary_back_materials_from_group(
        root,
        nil,
        MaterialTransparencyCache.new
      )
    end

    def inherit_group_material(root, entity_id)
      group = find_entity(root, entity_id)
      return empty_inheritance_result unless group && entity_type(group) == 'Group'
      return empty_inheritance_result unless material?(group)

      inherit_from_group(group, nil, MaterialTransparencyCache.new)
    end

    def inherit_all_group_materials(root)
      inherit_from_group(root, nil, MaterialTransparencyCache.new)
    end

    private

    def remove_edge_materials_from_group(group)
      entities = group.entities.to_a
      child_groups = entities.select { |entity| entity_type(entity) == 'Group' }

      unless child_groups.empty?
        return child_groups.sum { |child| remove_edge_materials_from_group(child) }
      end
      return 0 unless solid?(group)

      remove_edge_materials_from_entities(entities)
    end

    def remove_edge_materials_from_component_definitions(root, seen_definitions)
      count = 0
      traverse_component_definitions(root.entities.to_a, seen_definitions) do |entities|
        count += remove_edge_materials_from_entities(entities)
      end
      count
    end

    def traverse_component_definitions(entities, seen_definitions, &block)
      Array(entities).each do |entity|
        case entity_type(entity)
        when 'Group'
          next unless entity.respond_to?(:entities)

          traverse_component_definitions(entity.entities.to_a, seen_definitions, &block)
        when 'ComponentInstance'
          definition = entity.definition if entity.respond_to?(:definition)
          next unless definition&.respond_to?(:entities)

          key = component_definition_key(definition, entity)
          next if seen_definitions[key]

          seen_definitions[key] = true
          definition_entities = definition.entities.to_a
          yield(definition_entities) if solid?(entity)
          traverse_component_definitions(definition_entities, seen_definitions, &block)
        end
      end
    end

    def remove_edge_materials_from_entities(entities)
      Array(entities).count do |entity|
        next false unless entity_type(entity) == 'Edge' && material?(entity)

        entity.material = nil
        true
      end
    end

    def inherit_from_group(group, inherited_material, transparency)
      own_material = material?(group) ? group.material : nil
      effective_material = own_material || inherited_material
      result = empty_inheritance_result

      group.entities.each do |entity|
        case entity_type(entity)
        when 'Face'
          next if material?(entity) || effective_material.nil?

          entity.material = effective_material
          result[:painted_faces] += 1
          if transparency.transparent?(effective_material)
            entity.back_material = effective_material
            result[:painted_back_faces] += 1
          end
        when 'Group'
          merge_inheritance_result!(
            result,
            inherit_from_group(entity, effective_material, transparency)
          )
        end
      end

      if own_material
        group.material = nil
        result[:cleared_groups] += 1
      end

      result
    end

    def remove_unnecessary_back_materials_from_group(group, inherited_material, transparency)
      effective_group_material = material?(group) ? group.material : inherited_material
      removed_count = 0

      group.entities.each do |entity|
        case entity_type(entity)
        when 'Face'
          effective_material = entity.material || effective_group_material
          next unless back_material?(entity)
          next if transparency.transparent?(effective_material)

          entity.back_material = nil
          removed_count += 1
        when 'Group'
          removed_count += remove_unnecessary_back_materials_from_group(
            entity,
            effective_group_material,
            transparency
          )
        end
      end

      removed_count
    end

    def find_entity(root, entity_id)
      target_id = entity_id.to_i
      return root if entity_identifier(root) == target_id

      root.entities.each do |entity|
        return entity if entity_identifier(entity) == target_id
        next unless entity_type(entity) == 'Group'

        nested = find_entity(entity, target_id)
        return nested if nested
      end

      nil
    end

    def merge_inheritance_result!(result, nested)
      result[:painted_faces] += nested[:painted_faces]
      result[:painted_back_faces] += nested[:painted_back_faces]
      result[:cleared_groups] += nested[:cleared_groups]
    end

    def empty_inheritance_result
      { painted_faces: 0, painted_back_faces: 0, cleared_groups: 0 }
    end

    def component_definition_key(definition, instance)
      if definition.respond_to?(:persistent_id)
        persistent_id = definition.persistent_id
        return [:definition_persistent_id, persistent_id.to_s] if persistent_id && persistent_id.to_i != 0
      end
      if definition.respond_to?(:guid)
        guid = definition.guid.to_s
        return [:definition_guid, guid] unless guid.empty?
      end

      [:definition_object, definition.object_id]
    rescue StandardError
      [:instance, entity_identifier(instance)]
    end

    def solid?(entity)
      definition = entity.definition if entity.respond_to?(:definition)
      return definition.manifold? if definition&.respond_to?(:manifold?)

      entity.respond_to?(:manifold?) && entity.manifold?
    rescue StandardError
      false
    end

    def material?(entity)
      entity.respond_to?(:material) && !entity.material.nil?
    end

    def back_material?(entity)
      entity.respond_to?(:back_material) && !entity.back_material.nil?
    end

    def entity_identifier(entity)
      return entity.persistent_id.to_i if entity.respond_to?(:persistent_id)
      return entity.entityID.to_i if entity.respond_to?(:entityID)

      entity.object_id
    end

    def entity_type(entity)
      return entity.typename.to_s if entity.respond_to?(:typename)

      entity.class.name.to_s.split('::').last
    end
  end
end
