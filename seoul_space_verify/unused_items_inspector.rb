# frozen_string_literal: true
# encoding: UTF-8

require 'set'

module SeoulSpaceVerify
  class UnusedItemsInspector
    RULE_DEFINITIONS = {
      unused_items: {
        title: '미사용 항목 확인',
        description: '모델 전체의 Orphan Definition, 미사용 재질·태그·Environment·Style을 확인합니다.'
      }
    }.freeze

    CHECK_DEFINITIONS = {
      orphan_definitions: {
        title: 'Orphan Definition',
        description: '배치된 Instance에서 참조되지 않는 Component Definition',
        bulk_only: true
      },
      unused_materials: {
        title: '미사용 재질',
        description: '어떤 Entity의 앞면·뒷면·컨테이너에도 적용되지 않은 재질'
      },
      unused_tags: {
        title: '미사용 태그',
        description: '어떤 Entity에도 지정되지 않은 태그'
      },
      unused_environments: {
        title: '미사용 Environment',
        description: '현재 모델 또는 Scene에서 참조하지 않는 Environment'
      },
      unused_styles: {
        title: '미사용 Style',
        description: '현재 Style 또는 Scene에서 참조하지 않는 Style'
      }
    }.freeze

    class InspectionSession
      attr_reader :solid_count, :overlap_pair_count, :total_steps

      def initialize(inspector, model)
        @inspector = inspector
        @model = model
        @solid_count = 0
        @overlap_pair_count = 0
        @total_steps = 1
        @completed = false
        @cancelled = false
      end

      def advance
        return completed_payload if @completed

        inspection = @inspector.inspect(@model)
        @completed = true
        {
          ok: true,
          completed: true,
          current: 1,
          total: 1,
          percent: 100,
          label: '미사용 항목 확인',
          rule_id: 'unused_items',
          rule_current: 1,
          rule_total: 1,
          issue_count: inspection[:issue_count],
          rule: inspection[:rules].first,
          inspection: inspection
        }
      end

      def cancel
        @cancelled = true
        @completed = true
        inspection = @inspector.cancelled_inspection(@model)
        {
          ok: true,
          completed: true,
          cancelled: true,
          current: 0,
          total: 1,
          issue_count: 0,
          inspection: inspection
        }
      end

      private

      def completed_payload
        inspection = @cancelled ? @inspector.cancelled_inspection(@model) : @inspector.inspect(@model)
        {
          ok: true,
          completed: true,
          current: 1,
          total: 1,
          issue_count: inspection[:issue_count],
          inspection: inspection
        }
      end
    end

    def begin_inspection(model, _rule_ids = nil)
      InspectionSession.new(self, model)
    end

    def inspect(model)
      checks = current_candidates(model).map do |kind, items|
        definition = CHECK_DEFINITIONS.fetch(kind)
        bulk_only = definition[:bulk_only] == true
        {
          id: kind.to_s,
          title: definition[:title],
          description: definition[:description],
          bulk_only: bulk_only,
          severity: 'warning',
          count: items.length,
          truncated: false,
          show_details: !bulk_only,
          items: bulk_only ? [] : items.map { |item| item_payload(kind, item) }
        }
      end
      issue_count = checks.sum { |check| check[:count] }
      rule = {
        id: 'unused_items',
        title: RULE_DEFINITIONS[:unused_items][:title],
        description: RULE_DEFINITIONS[:unused_items][:description],
        status: 'completed',
        severity: 'warning',
        count: issue_count,
        warning_count: issue_count,
        error_count: 0,
        checks: checks
      }
      {
        ok: true,
        inspection_type: 'unused',
        cancelled: false,
        passed: issue_count.zero?,
        issue_count: issue_count,
        warning_count: issue_count,
        error_count: 0,
        root: model_root(model),
        rules: [rule]
      }
    end

    def cancelled_inspection(model)
      rule = {
        id: 'unused_items',
        title: RULE_DEFINITIONS[:unused_items][:title],
        description: RULE_DEFINITIONS[:unused_items][:description],
        status: 'cancelled',
        count: 0,
        warning_count: 0,
        error_count: 0,
        checks: []
      }
      {
        ok: true,
        inspection_type: 'unused',
        cancelled: true,
        passed: false,
        issue_count: 0,
        warning_count: 0,
        error_count: 0,
        root: model_root(model),
        rules: [rule]
      }
    end

    def remove(model, kind, entity_ids = [])
      kind = normalize_kind(kind)
      return purge_orphan_definitions(model) if kind == :orphan_definitions

      candidates = current_candidates(model).fetch(kind)
      requested_ids = Array(entity_ids).map(&:to_s).to_set
      targets = candidates.select { |item| requested_ids.include?(entity_identifier(item)) }
      collection = collection_for(model, kind)
      before_ids = collection_items(collection).map { |item| entity_identifier(item) }.to_set
      targets.each { |item| remove_item(collection, kind, item) }
      after_ids = collection_items(collection).map { |item| entity_identifier(item) }.to_set
      (before_ids - after_ids).length
    end

    private

    def current_candidates(model)
      entities = all_entities(model)
      {
        orphan_definitions: orphan_definitions(model),
        unused_materials: unused_materials(model, entities),
        unused_tags: unused_tags(model, entities),
        unused_environments: unused_environments(model),
        unused_styles: unused_styles(model)
      }
    end

    def orphan_definitions(model)
      definitions = collection_items(model.definitions)
      definitions.reject do |definition|
        image = definition.respond_to?(:image?) && definition.image?
        used = if definition.respond_to?(:count_instances)
                 definition.count_instances.to_i.positive?
               else
                 reachable_definition_ids(model).include?(entity_identifier(definition))
               end
        image || used
      end
    end

    def reachable_definition_ids(model)
      visited = Set.new
      visit = lambda do |entities|
        collection_items(entities).each do |entity|
          next unless entity.respond_to?(:definition)

          definition = entity.definition
          next unless definition

          identifier = entity_identifier(definition)
          next unless visited.add?(identifier)

          visit.call(definition.entities) if definition.respond_to?(:entities)
        end
      end
      visit.call(model.entities) if model.respond_to?(:entities)
      visited
    end

    def unused_materials(model, entities)
      used = Set.new
      entities.each do |entity|
        used.add(entity_identifier(entity.material)) if entity.respond_to?(:material) && entity.material
        if entity.respond_to?(:back_material) && entity.back_material
          used.add(entity_identifier(entity.back_material))
        end
      end
      collection_items(model.materials).reject { |material| used.include?(entity_identifier(material)) }
    end

    def unused_tags(model, entities)
      layers = collection_items(model.layers)
      default_layer = begin
        model.layers[0]
      rescue StandardError
        layers.first
      end
      used = entities.each_with_object(Set.new) do |entity, identifiers|
        layer = entity.layer if entity.respond_to?(:layer)
        identifiers.add(entity_identifier(layer)) if layer
      end
      layers.reject do |layer|
        layer.equal?(default_layer) || used.include?(entity_identifier(layer))
      end
    end

    def unused_environments(model)
      environments = model.environments
      used = Set.new
      current = environments.current if environments.respond_to?(:current)
      used.add(entity_identifier(current)) if current
      collection_items(model.pages).each do |page|
        next if page.respond_to?(:use_environment?) && !page.use_environment?

        environment = page.environment if page.respond_to?(:environment)
        used.add(entity_identifier(environment)) if environment
      end
      collection_items(environments).reject do |environment|
        used.include?(entity_identifier(environment))
      end
    end

    def unused_styles(model)
      styles = model.styles
      used = Set.new
      selected = styles.selected_style if styles.respond_to?(:selected_style)
      used.add(entity_identifier(selected)) if selected
      collection_items(model.pages).each do |page|
        next if page.respond_to?(:use_style?) && !page.use_style?

        style = page.style if page.respond_to?(:style)
        used.add(entity_identifier(style)) if style
      end
      collection_items(styles).reject { |style| used.include?(entity_identifier(style)) }
    end

    def all_entities(model)
      collections = []
      collections << model.entities if model.respond_to?(:entities)
      collection_items(model.definitions).each do |definition|
        collections << definition.entities if definition.respond_to?(:entities)
      end
      collections.flat_map { |entities| collection_items(entities) }
    end

    def purge_orphan_definitions(model)
      before_ids = orphan_definitions(model).map { |definition| entity_identifier(definition) }.to_set
      model.definitions.purge_unused
      remaining_ids = collection_items(model.definitions).map { |definition| entity_identifier(definition) }.to_set
      (before_ids - remaining_ids).length
    end

    def collection_for(model, kind)
      {
        unused_materials: model.materials,
        unused_tags: model.layers,
        unused_environments: model.environments,
        unused_styles: model.styles
      }.fetch(kind)
    end

    def remove_item(collection, kind, item)
      case kind
      when :unused_materials, :unused_tags
        collection.remove(item)
      when :unused_environments
        collection.remove(item)
      when :unused_styles
        collection.remove_style(item)
      end
    end

    def normalize_kind(kind)
      candidate = kind.to_s.to_sym
      return candidate if CHECK_DEFINITIONS.key?(candidate)

      raise ArgumentError, '제거할 미사용 항목 유형을 확인할 수 없습니다.'
    end

    def collection_items(collection)
      return [] unless collection

      collection.to_a
    rescue StandardError
      []
    end

    def item_payload(kind, item)
      {
        id: entity_identifier(item),
        name: item_name(kind, item),
        detail: item_detail(kind, item)
      }
    end

    def item_name(kind, item)
      candidates = case kind
                   when :unused_materials
                     %i[display_name name]
                   else
                     %i[name display_name]
                   end
      candidates.each do |method_name|
        next unless item.respond_to?(method_name)

        value = item.public_send(method_name).to_s.strip
        return value unless value.empty?
      end
      '(이름 없음)'
    end

    def item_detail(kind, item)
      return "GUID #{item.guid}" if kind == :orphan_definitions && item.respond_to?(:guid)

      "ID #{entity_identifier(item)}"
    end

    def entity_identifier(entity)
      return '' unless entity
      return entity.persistent_id.to_s if entity.respond_to?(:persistent_id) && entity.persistent_id
      return entity.entityID.to_s if entity.respond_to?(:entityID) && entity.entityID
      return entity.guid.to_s if entity.respond_to?(:guid) && entity.guid

      entity.object_id.to_s
    end

    def model_root(model)
      path = model.respond_to?(:path) ? model.path.to_s : ''
      name = path.empty? ? '모델 전체' : File.basename(path.tr('\\', '/'))
      { name: name, entity_id: nil }
    end
  end
end
