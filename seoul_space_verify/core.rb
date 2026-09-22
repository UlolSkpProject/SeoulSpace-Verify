# frozen_string_literal: true
# encoding: UTF-8

require 'sketchup.rb'
require_relative 'seoul_space_toolbar'

unless defined?(SeoulSpacePluginsMenu)
  module SeoulSpacePluginsMenu
    EXPECTED_GROUPS = %i[tag rm verify indoorgml obj manager].freeze
    FALLBACK_DELAY = 0.25
    @groups = {}
    @timer_id = nil
    @built = false

    class << self
      def korean?
        return false unless defined?(::Sketchup) && ::Sketchup.respond_to?(:get_locale)
        ::Sketchup.get_locale.to_s.downcase.start_with?('ko')
      end

      def text(english, korean)
        korean? ? korean : english
      end

      def add_group
        target_menu = menu
        target_menu.add_separator if @group_registered
        result = yield(target_menu)
        @group_registered = true
        result
      end

      def register(group, order:, &builder)
        raise ArgumentError, 'menu builder is required' unless builder
        @groups[group.to_sym] = { order: Integer(order), builder: builder }

        if ready?
          cancel_timer
          build
        else
          schedule_build
        end
      end

      private

      def menu
        @menu ||= ::UI.menu('Extensions').add_submenu(
          text('SeoulSpace Plugins', 'SeoulSpace 플러그인')
        )
      end

      def ready?
        (EXPECTED_GROUPS - @groups.keys).empty?
      end

      def schedule_build
        return if @built
        return unless ::UI.respond_to?(:start_timer)
        cancel_timer
        @timer_id = ::UI.start_timer(FALLBACK_DELAY, false) do
          @timer_id = nil
          build
        end
      end

      def cancel_timer
        return unless @timer_id
        ::UI.stop_timer(@timer_id)
        @timer_id = nil
      rescue StandardError
        @timer_id = nil
      end

      def build
        return if @built || @groups.empty?
        target_menu = menu
        @groups.values.sort_by { |group| group[:order] }.each_with_index do |group, index|
          target_menu.add_separator if index.positive?
          group[:builder].call(target_menu)
        end
        @built = true
      rescue StandardError => e
        puts "[SeoulSpacePluginsMenu] Build failed: #{e.class}: #{e.message}"
      end
    end
  end
end

module SeoulSpaceVerify
  ROOT_PATH = __dir__ unless const_defined?(:ROOT_PATH, false)

  require_relative 'material_transparency_cache'
  require_relative 'face_orientation_inspector'
  require_relative 'solid_overlap_inspector'
  require_relative 'bounding_box_inspector'
  require_relative 'modeling_inspector'
  require_relative 'modeling_material_service'
  require_relative 'model_focus_service'
  require_relative 'overlap_overlay'
  require_relative 'application'
  require_relative 'ui/main_dialog'

  class << self
    def show_dialog
      main_dialog.show
    end

    def close_dialog
      @main_dialog&.close
      @main_dialog = nil
      @application = nil
    end

    def register_ui
      return if @ui_registered

      @command = ::UI::Command.new(
        SeoulSpacePluginsMenu.text('SeoulSpace Verify', '모델 점검')
      ) { show_dialog }
      description = SeoulSpacePluginsMenu.text(
        'Check the validity of Modeling, RM, and Bounding Box structures.',
        'Modeling, RM, Bounding Box의 유효성을 점검합니다.'
      )
      @command.tooltip = SeoulSpacePluginsMenu.text('Model Check', '모델 점검')
      @command.status_bar_text = description

      icon_path = File.join(ROOT_PATH, 'icons', 'verify.svg')
      if File.file?(icon_path)
        @command.small_icon = icon_path
        @command.large_icon = icon_path
      end

      SeoulSpacePluginsMenu.register(:verify, order: 30) { |menu| menu.add_item(@command) }

      SeoulSpaceToolbar.register(:verify, order: 30, items: [@command])

      @ui_registered = true
    end

    private

    def application
      @application ||= Application.new
    end

    def main_dialog
      @main_dialog ||= UI::MainDialog.new(application)
    end
  end
end

SeoulSpaceVerify.register_ui
