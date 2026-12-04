# frozen_string_literal: true

require_relative "build_scope"
require_relative "prop_controls"

module Ruflet
  module UI
    # What a builder does with a block, and the warnings for what it cannot
    # use.
    #
    # A builder whose control has a `controls` list (column, list_view,
    # expansion_tile, ...) hands its block to build_widget, which appends the
    # block's controls to that list. Any other child slot is filled through
    # BlockSlotMethods#fill_block_slot: the block runs in a nested
    # WidgetBuilder, and its first control becomes `content`, or all of them
    # become the list slot (`actions`, `destinations`, `options`, `items`,
    # `tabs`, `rows`, `shapes`). A call that passes the slot explicitly keeps
    # what it did before blocks were read there: the block is not run, and a
    # warning says so once.
    #
    # A control that is pressed (a `content` slot and an `on_click` event:
    # the buttons, the floating action button, menu items, sheet and dialog
    # actions) never runs its block. `elevated_button(on_click: h) { save }`
    # read as a handler would run `save` while building the page, so its
    # block is reported once and ignored, as it always was.
    #
    # The other builders that dropped their block before #135 run it now,
    # but an app written then may pass one that was never meant to build
    # children. Such a call keeps sending what it sent before (see
    # BlockSlotMethods#run_new_slot_block).
    module BlockSlots
      @warned = {}

      class << self
        # Prints +message+ once per +key+ for the life of the process, so a
        # view rebuilt on every event does not repeat it.
        def warn_once(key, message)
          return if @warned.key?(key)

          @warned[key] = true
          Kernel.warn("[ruflet] #{message}")
        end

        # For tests: forget which warnings were printed.
        def reset_warnings!
          @warned.clear
        end

        # A children list keeps only controls. nil and false are left out
        # silently, as conditional children (`[a, (b if c)]`) rely on; anything
        # else is reported once per control type and class.
        def dropped_child(owner, child)
          return if child.nil? || child == false

          kind = child.class.name
          warn_once(
            "child:#{owner}:#{kind}",
            "#{owner} dropped a #{kind} child: a children list takes controls (wrap text in text(...)); nil and false are skipped"
          )
        end
      end
    end

    # Private helpers for the builder methods in UI::ControlMethods.
    module BlockSlotMethods
      private

      # Where services built in a slot block go. WidgetBuilder returns its
      # own list, as its blocks do. Ruflet::DSL::App runs a slot block on
      # itself instead (see App#block_slot_children).
      def block_services = nil

      # What a slot block can change in this builder before it raises, so
      # run_new_slot_block can put it back. WidgetBuilder and Ruflet::DSL::App
      # say what they hold; a builder that holds nothing keeps nothing.
      def block_slot_state = nil
      def restore_block_slot_state(_state) = nil

      def block_slot_given?(props, slot)
        !(props[slot].nil? && props[slot.to_s].nil?)
      end

      # The controls +block+ builds, collected as WidgetBuilder#control
      # collects a block's: everything built in it, plus a control it returns
      # that was built elsewhere.
      def block_slot_children(block)
        nested = Ruflet::WidgetBuilder.new(services: block_services)
        result = BuildScope.within(nested) { nested.instance_eval(&block) }
        children = PropControls.release(nested.children)
        if result.is_a?(Ruflet::Control) && !children.any? { |child| child.equal?(result) }
          children << result
        end
        children
      end

      # The children list a call passed, as build_widget reads it
      # (`children:` or `controls:`), or +also+ when that is given.
      def block_children_key(props, also = nil)
        return :children if block_slot_given?(props, :children)
        return :controls if block_slot_given?(props, :controls)

        also if also && block_slot_given?(props, also)
      end

      # The builders that dropped their block before #135 run it now. An app
      # written then may pass one that was never meant to build children: an
      # event handler (`dropdown(on_change: h) { |e| apply(e) }`), or code
      # that only works where it was written (`{ refresh_colors }` calls a
      # method of the view, which the builder does not have). Such a call
      # keeps sending what it sent then:
      #
      # - A block that takes arguments is not run. A builder's block is given
      #   nothing it can use, so one that names a parameter is a handler.
      # - A block that raises is dropped. The services it built, the
      #   controls it took from where they were attached (PropControls
      #   reclaim) and, in a DSL app, the controls and ids it added are put
      #   back; a warning names the error once; and the call sends what it
      #   sends without a block. Other code the block ran before it raised
      #   (a method it called, a variable it set) is not undone.
      #
      # Yields the proc to run in place of +block+ and returns what the yield
      # returns, or nil when the call should be built without its block.
      def run_new_slot_block(name, block)
        unless block.arity.zero?
          BlockSlots.warn_once(
            "arguments:#{name}",
            "#{name} does not run a block that takes arguments: a builder's block builds its children and is given nothing; pass an event handler as an on_*: argument"
          )
          return nil
        end

        state = block_slot_state
        inside = false
        guarded = proc do
          inside = true
          result = instance_exec(&block)
          inside = false
          result
        end
        journal = PropControls.begin_reclaims
        undone = false
        begin
          yield guarded
        rescue StandardError => error
          raise unless inside

          PropControls.end_reclaims(journal, undo: true)
          undone = true
          restore_block_slot_state(state)
          warn_block_raised(name, error)
          nil
        ensure
          PropControls.end_reclaims(journal, undo: false) unless undone
        end
      end

      def warn_block_raised(name, error)
        trace = error.backtrace || []
        where = trace.find { |line| !line.include?("/lib/ruflet_ui") } || trace.first
        BlockSlots.warn_once(
          "raised:#{name}:#{error.class}:#{where}",
          "#{name} ignored its block, which raised #{error.class}: #{error.message}#{" (#{where})" if where}; " \
          "#{name} is built as it was before it read its block (a builder's block builds its children; pass event handlers as on_*: arguments)"
        )
      end

      def warn_block_beside_slot(name, slot)
        BlockSlots.warn_once(
          "given:#{name}",
          "#{name} ignores its block because #{slot}: was given; pass the #{slot} or build it in the block, not both"
        )
      end

      # A builder block turns a method it does not know into a generic
      # control, so a block written as an event handler
      # (`dropdown(on_change: h) { apply(@color) }`) builds one for each call
      # in it. A control type no Ruby class registers is reported once. A
      # Dart-only extension control is built that way on purpose, so the
      # warning says that case is fine.
      def warn_unregistered_block_controls(name, controls)
        controls.each do |control|
          type = control.type.to_s
          next if ControlFactory.known_control?(type)

          BlockSlots.warn_once(
            "unregistered:#{name}:#{type}",
            "#{name}'s block built `#{type}`, a control type no Ruby class registers. " \
            "That is expected for a Dart-only extension control; if the call was meant to run on an event, pass it as an on_*: handler instead"
          )
        end
      end

      # Puts the controls +block+ builds into +slot+ of +props+ and returns
      # +props+. +name+ is the helper, for warnings. +legacy+ is set for the
      # builders that ran their block before #135, which still always do.
      def fill_block_slot(name, slot, props, block, legacy: false)
        return props unless block

        if block_slot_given?(props, slot)
          warn_block_beside_slot(name, slot)
          return props
        end

        children =
          if legacy
            block_slot_children(block)
          else
            run_new_slot_block(name, block) { |guarded| block_slot_children(guarded) }
          end
        return props if children.nil?

        warn_unregistered_block_controls(name, children)
        return props if children.empty?

        if slot == :content
          if children.length > 1
            BlockSlots.warn_once(
              "many:#{name}",
              "#{name} takes one content control, but its block built #{children.length}; keeping the first (wrap them in column { ... })"
            )
          end
          props[:content] = children.first
        else
          props[slot] = children
        end
        props
      end

      def build_with_block_slot(type, name, slot, props, block, legacy: false)
        build_widget(type, **fill_block_slot(name, slot, props, block, legacy: legacy))
      end

      # list_view, expansion_tile, page_view, search_bar and the other
      # builders with a `controls` list took no block before #135. Their
      # block's controls now go into that list, as column's do. A call that
      # passes the list too (children: or controls:, or +also+:
      # segmented_button's segments:) still sends only what it passed: the
      # block is not run, and a warning says so once.
      def build_with_block_children(type, name, props, block, also: nil)
        return build_widget(type, **props) unless block

        given = block_children_key(props, also)
        if given
          warn_block_beside_slot(name, given)
          return build_widget(type, **props)
        end

        control = run_new_slot_block(name, block) { |guarded| build_widget(type, **props, &guarded) }
        return build_widget(type, **props) if control.nil?

        warn_unregistered_block_controls(name, control.children)
        control
      end

      # container, gesture_detector, pagelet, tabs, draggable, drag_target,
      # navigation_bar, navigation_rail and tab_bar ran their block before its
      # controls were put into their slot, and appended them to `controls`,
      # which their renderers never read. A call that passes the slot too
      # still does that, so its output is unchanged.
      def build_with_legacy_block_slot(type, name, slot, props, block)
        return build_widget(type, **props, &block) if block && block_slot_given?(props, slot)

        build_with_block_slot(type, name, slot, props, block, legacy: true)
      end

      # The block of a control that is pressed is never run (see BlockSlots).
      def ignore_block(name, block)
        return unless block

        BlockSlots.warn_once(
          "ignored:#{name}",
          "#{name} does not run its block: pass the content as an argument (#{name}(text(\"...\"))) and a click handler as on_click:"
        )
      end

      # cupertino_segmented_button and cupertino_sliding_segmented_button
      # check their children before building, so a block's controls are
      # collected first. Children passed too keep the block unrun, as in
      # build_with_block_children.
      def segmented_block_children(name, children, props, block)
        return children unless block

        given = children.nil? ? block_children_key(props) : :children
        if given
          warn_block_beside_slot(name, given)
          return children
        end

        controls = run_new_slot_block(name, block) { |guarded| block_slot_children(guarded) }
        return children if controls.nil?

        warn_unregistered_block_controls(name, controls)
        controls
      end
    end
  end
end
