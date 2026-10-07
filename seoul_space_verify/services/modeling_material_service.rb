# frozen_string_literal: true
# encoding: UTF-8

require_relative 'material_transparency_cache'

module SeoulSpaceVerify
  class ModelingMaterialService
    def remove_edge_materials(root)
      remove_edge_materials_from_container(root, {})
    end

    def remove_back_material_entity(face)
      return 0 unless face && entity_type(face) == 'Face' && back_material?(face)

      face.back_material = nil
      1
    end

    def copy_front_material_to_back_entity(face)
      return 0 unless face && entity_type(face) == 'Face'
      return 0 if back_material?(face) || !material?(face)

      face.back_material = face.material
      1
    end

    def inherit_group_material(root, entity_id)
      group = find_entity(root, entity_id, {})
      return empty_inheritance_result unless group && entity_type(group) == 'Group'
      return empty_inheritance_result unless material?(group)

      inherit_from_group(group, nil, MaterialTransparencyCache.new)
    end

    def inherit_all_group_materials(root)
      transparency = MaterialTransparencyCache.new
      result = inherit_from_group(root, nil, transparency)
      merge_inheritance_result!(
        result,
        inherit_group_materials_from_component_definitions(root, transparency)
      )
      result
    end

    private

    def remove_edge_materials_from_container(container, seen_definitions)
      entities = edge_container_entities(container)
      return 0 unless entities

      if entity_type(container) == 'ComponentInstance'
        definition = container.definition if container.respond_to?(:definition)
        key = component_definition_key(definition, container)
        return 0 if seen_definitions[key]

        seen_definitions[key] = true
      end

      child_containers = entities.to_a.select do |entity|
        %w[Group ComponentInstance].include?(entity_type(entity))
      end
      terminal = (entity_type(container) == 'ComponentInstance' && solid?(container)) ||
                 child_containers.empty?
      if terminal
        return 0 unless solid?(container)

        return remove_edge_materials_from_entities(entities)
      end

      child_containers.sum do |child|
        remove_edge_materials_from_container(child, seen_definitions)
      end
    end

    def edge_container_entities(container)
      return container.entities if entity_type(container) == 'Group' && container.respond_to?(:entities)

      if entity_type(container) == 'ComponentInstance' && container.respond_to?(:definition)
        definition = container.definition
        return definition.entities if definition&.respond_to?(:entities)
      end
      nil
    rescue StandardError
      nil
    end

    def remove_edge_materials_from_entities(entities)
      entities.to_a.count do |entity|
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

    def inherit_group_materials_from_component_definitions(root, transparency)
      result = empty_inheritance_result
      each_unique_component_definition(root.entities.to_a, {}) do |entities|
        entities.to_a.each do |entity|
          next unless entity_type(entity) == 'Group'

          merge_inheritance_result!(result, inherit_from_group(entity, nil, transparency))
        end
      end
      result
    end

    def each_unique_component_definition(entities, seen_definitions, &block)
      Array(entities).each do |entity|
        case entity_type(entity)
        when 'Group'
          each_unique_component_definition(entity.entities.to_a, seen_definitions, &block)
        when 'ComponentInstance'
          definition = entity.definition if entity.respond_to?(:definition)
          next unless definition&.respond_to?(:entities)

          key = component_definition_key(definition, entity)
          next if seen_definitions[key]

          seen_definitions[key] = true
          yield(definition.entities)
          each_unique_component_definition(definition.entities.to_a, seen_definitions, &block)
        end
      end
    end

    def find_entity(root, entity_id, seen_definitions)
      target_id = entity_id.to_i
      return root if entity_identifier(root) == target_id

      root.entities.each do |entity|
        return entity if entity_identifier(entity) == target_id
        nested = case entity_type(entity)
                 when 'Group'
                   find_entity(entity, target_id, seen_definitions)
                 when 'ComponentInstance'
                   find_entity_in_component_definition(entity, target_id, seen_definitions)
                 end
        return nested if nested
      end

      nil
    end

    def find_entity_in_component_definition(instance, target_id, seen_definitions)
      definition = instance.definition if instance.respond_to?(:definition)
      return nil unless definition&.respond_to?(:entities)

      key = component_definition_key(definition, instance)
      return nil if seen_definitions[key]

      seen_definitions[key] = true
      definition.entities.each do |entity|
        return entity if entity_identifier(entity) == target_id
        nested = case entity_type(entity)
                 when 'Group'
                   find_entity(entity, target_id, seen_definitions)
                 when 'ComponentInstance'
                   find_entity_in_component_definition(entity, target_id, seen_definitions)
                 end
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
