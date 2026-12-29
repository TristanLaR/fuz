# frozen_string_literal: true

require "prism"

module Probes
  # Development-only static expansion for simple parameterized specs.
  #
  # This module only interprets Prism syntax nodes whose values are literals
  # or previously bound literals. It never evaluates spec source, loads spec
  # files, resolves constants, or calls methods named by the input. Unknown
  # expressions, commands, bindings, paths, and configuration stay DYNAMIC.
  module SpecExpansion
    DYNAMIC = Object.new.freeze

    MAX_LITERAL_DEPTH = 32
    MAX_LITERAL_ITEMS = 1024
    MAX_STRING_BYTES = 1 << 20
    MAX_EACH_ITEMS = 64
    MAX_EACH_DEPTH = 8
    MAX_BINDING_COMBINATIONS = 1024

    LetDef = Struct.new(:body, :scope, keyword_init: true)

    class Scope
      attr_accessor :extended
      attr_reader :shared, :parent, :locals, :lets, :depth, :combination_count

      def initialize(parent = nil, locals = {}, depth: 0, combination_count: nil)
        @parent = parent
        @extended = parent&.extended
        @shared = {}
        @locals = {}
        locals.each { |name, value| @locals[name.to_sym] = value }
        @lets = {}
        @depth = depth
        @combination_count = combination_count || (parent ? parent.combination_count : 1)
      end

      def child(locals = {}, depth: @depth, combination_count: @combination_count)
        self.class.new(self, locals, depth: depth, combination_count: combination_count)
      end

      def update_local(name, value)
        @locals[name.to_sym] = value
      end

      def register_let(name, let_def)
        @lets[name.to_sym] = let_def
      end

      def lookup_local(name)
        name = name.to_sym
        return @locals[name] if @locals.key?(name)
        return parent.lookup_local(name) if parent

        DYNAMIC
      end

      def lookup_let(name)
        name = name.to_sym
        return @lets[name] if @lets.key?(name)
        return parent.lookup_let(name) if parent

        nil
      end
    end

    module_function

    def resolve(node, scope, lets_scope: scope, stack: [], depth: 0)
      return DYNAMIC if node.nil? || depth > MAX_LITERAL_DEPTH

      case node
      when Prism::SymbolNode
        symbol = node.unescaped.to_sym
        symbol.to_s.valid_encoding? ? symbol : DYNAMIC
      when Prism::StringNode
        string_value(node.unescaped)
      when Prism::InterpolatedStringNode
        resolve_interpolated_string(node, scope, lets_scope, stack, depth)
      when Prism::TrueNode then true
      when Prism::FalseNode then false
      when Prism::NilNode then nil
      when Prism::IntegerNode, Prism::FloatNode then node.value
      when Prism::ArrayNode
        resolve_array(node, scope, lets_scope, stack, depth)
      when Prism::HashNode, Prism::KeywordHashNode
        resolve_hash(node, scope, lets_scope, stack, depth)
      when Prism::LocalVariableReadNode
        scope.lookup_local(node.name)
      when Prism::ParenthesesNode
        resolve_parentheses(node, scope, lets_scope, stack, depth)
      when Prism::StatementsNode
        return DYNAMIC unless node.body.size == 1

        resolve(node.body.first, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
      when Prism::CallNode
        resolve_call(node, scope, lets_scope, stack, depth)
      else
        DYNAMIC
      end
    end

    def resolve_let(let_def, current_scope)
      return DYNAMIC if let_def.nil?
      return DYNAMIC unless let_def.is_a?(LetDef)

      resolve(
        let_def.body, let_def.scope,
        lets_scope: current_scope, stack: [let_def], depth: 0
      )
    end

    def scalar_to_s(value)
      case value
      when String then value
      when Symbol then value.to_s
      when Integer, Float then value.to_s
      when true then "true"
      when false then "false"
      when nil then ""
      else DYNAMIC
      end
    end

    # Extract ordered required parameter names for a simple block. Returns nil
    # when the parameter list cannot be represented as a literal each binding.
    def simple_block_params(block)
      params = block.parameters
      return [] if params.nil?
      return nil unless params.is_a?(Prism::BlockParametersNode)
      return nil unless params.locals.empty?

      inner = params.parameters
      return [] if inner.nil?
      return nil unless inner.is_a?(Prism::ParametersNode)
      return nil unless inner.optionals.empty? && inner.rest.nil? && inner.posts.empty? &&
                        inner.keywords.empty? && inner.keyword_rest.nil? && inner.block.nil?

      inner.requireds.map do |required|
        return nil unless required.is_a?(Prism::RequiredParameterNode)

        required.name
      end
    end

    def block_parameter_names(block)
      params = block.parameters
      return [] if params.nil?
      return [] unless params.is_a?(Prism::BlockParametersNode)

      names = []
      params.locals.each { |local| names << local.name if local.respond_to?(:name) }
      inner = params.parameters
      if inner.is_a?(Prism::ParametersNode)
        names.concat(parameter_node_names(inner.requireds))
        names.concat(parameter_node_names(inner.optionals))
        names.concat(parameter_node_names(inner.posts))
        names.concat(parameter_node_names([inner.rest].compact))
        names.concat(parameter_node_names(inner.keywords))
        names.concat(parameter_node_names([inner.keyword_rest].compact))
        names.concat(parameter_node_names([inner.block].compact))
      end
      names.compact.uniq
    end

    def bind_each_element(element, params)
      return {} if params.empty?
      return { params.first => element } if params.length == 1

      if element.is_a?(Array)
        params.each_with_index.to_h { |name, index| [name, index < element.length ? element[index] : nil] }
      else
        bindings = { params.first => element }
        params.drop(1).each { |name| bindings[name] = nil }
        bindings
      end
    end

    def apply_replacements(source, replacements)
      result = source
      replacements.each do |name, value|
        # gsub can inject the entire pre/post-match string for each hit.
        # Reject those backreferences and bound each substitution separately.
        return DYNAMIC if value.match?(/\\[`']/) && result.include?("%{#{name}}")

        { "%" => value, "^" => "^" * value.length, "_" => " " * value.length }.each do |prefix, text|
          token = "#{prefix}{#{name}}"
          next unless result.include?(token)

          return DYNAMIC if result.bytesize + result.scan(token).size * text.bytesize > MAX_STRING_BYTES

          result = result.gsub(token, text)
          return DYNAMIC if result.bytesize > MAX_STRING_BYTES
        end
      end
      result
    rescue StandardError
      DYNAMIC
    end

    def resolve_array(node, scope, lets_scope, stack, depth)
      return DYNAMIC if node.elements.length > MAX_LITERAL_ITEMS

      values = node.elements.map do |element|
        value = resolve(element, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        return DYNAMIC if value.equal?(DYNAMIC)

        value
      end
      values
    end

    def resolve_hash(node, scope, lets_scope, stack, depth)
      return DYNAMIC if node.elements.length > MAX_LITERAL_ITEMS

      node.elements.each_with_object({}) do |element, result|
        return DYNAMIC unless element.is_a?(Prism::AssocNode)

        key = resolve(element.key, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        return DYNAMIC unless key.is_a?(String) || key.is_a?(Symbol)

        value = resolve(element.value, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        return DYNAMIC if value.equal?(DYNAMIC)

        result[key] = value
      end
    end

    def resolve_interpolated_string(node, scope, lets_scope, stack, depth)
      result = +""
      node.parts.each do |part|
        case part
        when Prism::StringNode
          text = string_value(part.unescaped)
          return DYNAMIC if text.equal?(DYNAMIC)

          result << text
        when Prism::EmbeddedStatementsNode
          statements = part.statements
          return DYNAMIC unless statements.is_a?(Prism::StatementsNode) && statements.body.size == 1

          value = resolve(statements.body.first, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
          text = scalar_to_s(value)
          return DYNAMIC if text.equal?(DYNAMIC)

          result << text
        else
          return DYNAMIC
        end
        return DYNAMIC if result.bytesize > MAX_STRING_BYTES
      end
      string_value(result)
    end

    def resolve_parentheses(node, scope, lets_scope, stack, depth)
      body = node.body
      return DYNAMIC unless body.is_a?(Prism::StatementsNode) && body.body.size == 1

      resolve(body.body.first, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
    end

    def resolve_call(node, scope, lets_scope, stack, depth)
      arguments = node.arguments&.arguments || []

      if node.receiver.nil? && arguments.empty? && node.block.nil?
        let_def = lets_scope.lookup_let(node.name)
        return DYNAMIC unless let_def
        return DYNAMIC if stack.include?(let_def)

        return resolve(
          let_def.body, let_def.scope,
          lets_scope: lets_scope, stack: stack + [let_def], depth: depth + 1
        )
      end

      return DYNAMIC unless node.block.nil?

      if scope.extended && node.receiver && %i[length size * + -].include?(node.name)
        left = resolve(node.receiver, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        if %i[length size].include?(node.name) && arguments.empty?
          return left.is_a?(String) ? left.length : DYNAMIC
        end
        if arguments.size == 1 && %i[* + -].include?(node.name)
          right = resolve(arguments.first, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
          return resolve_addition(left, right) if node.name == :+ && !left.is_a?(Integer)
          return DYNAMIC unless right.is_a?(Integer) && right.abs <= MAX_STRING_BYTES

          if node.name == :*
            return DYNAMIC unless ["^", " "].include?(left) && right.between?(0, 4096)

            return left * right
          end
          return DYNAMIC unless left.is_a?(Integer) && left.abs <= MAX_STRING_BYTES

          result = node.name == :+ ? left + right : left - right
          return result.abs <= MAX_STRING_BYTES ? result : DYNAMIC
        end
      end

      if node.name == :freeze && arguments.empty?
        return resolve(node.receiver, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
      end

      if node.name == :[] && arguments.length == 1
        base = resolve(node.receiver, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        key = resolve(arguments.first, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        return DYNAMIC if base.equal?(DYNAMIC) || key.equal?(DYNAMIC)

        return resolve_index(base, key)
      end

      if node.name == :+ && arguments.length == 1
        left = resolve(node.receiver, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        right = resolve(arguments.first, scope, lets_scope: lets_scope, stack: stack, depth: depth + 1)
        return DYNAMIC if left.equal?(DYNAMIC) || right.equal?(DYNAMIC)

        return resolve_addition(left, right)
      end

      DYNAMIC
    end

    def resolve_index(base, key)
      case base
      when Array
        return DYNAMIC unless key.is_a?(Integer)
        return nil if key < -base.length || key >= base.length

        base[key]
      when Hash
        return DYNAMIC unless scalar_hash_key?(key)

        base[key]
      else
        DYNAMIC
      end
    end

    def resolve_addition(left, right)
      if left.is_a?(Array) && right.is_a?(Array)
        return DYNAMIC if left.length + right.length > MAX_LITERAL_ITEMS

        left + right
      elsif left.is_a?(String) && right.is_a?(String)
        return DYNAMIC if left.bytesize + right.bytesize > MAX_STRING_BYTES

        left + right
      else
        DYNAMIC
      end
    end

    def scalar_hash_key?(key)
      key.is_a?(String) || key.is_a?(Symbol) || key.is_a?(Integer) ||
        key.is_a?(Float) || key == true || key == false || key.nil?
    end

    def string_value(value)
      return DYNAMIC unless value.is_a?(String)

      text = value.dup.force_encoding(Encoding::UTF_8)
      return DYNAMIC unless text.valid_encoding? && text.bytesize <= MAX_STRING_BYTES

      text
    end

    def parameter_node_names(nodes)
      nodes.flat_map do |node|
        case node
        when Prism::RequiredParameterNode, Prism::OptionalParameterNode, Prism::RestParameterNode,
             Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode,
             Prism::KeywordRestParameterNode, Prism::BlockParameterNode
          [node.name]
        when Prism::MultiTargetNode
          parameter_node_names(node.lefts) + parameter_node_names([node.rest].compact) +
            parameter_node_names(node.rights)
        else
          []
        end
      end
    end

    # Walks a parsed spec and yields each expectation call with the static
    # lexical Scope at that point. Simple `.each` calls over literal arrays or
    # hashes are expanded; other blocks are visited once with unknown params.
    class Walker
      EXPECTATIONS = %i[expect_offense expect_no_offenses assert_offense assert_no_offenses].freeze

      def initialize(&on_expectation)
        @on_expectation = on_expectation
      end

      def walk(root, extended: false)
        scope = Scope.new
        scope.extended = extended
        @shared_calls = 0
        @shared_nodes = 0
        visit(root, scope)
      end

      private

      def visit(node, scope)
        return if node.nil?
        if @inside_shared
          @shared_nodes += 1
          return if @shared_nodes > MAX_SHARED_NODES
        end

        case node
        when Prism::StatementsNode
          visit_statements(node, scope)
        when Prism::CallNode
          if EXPECTATIONS.include?(node.name)
            @on_expectation.call(node, scope)
          end
          visit_call(node, scope)
        when Prism::BlockNode
          visit_block(node, scope)
        when Prism::LocalVariableWriteNode
          value = SpecExpansion.resolve(node.value, scope)
          visit(node.value, scope)
          scope.update_local(node.name, value)
        when Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode,
             Prism::LocalVariableOrWriteNode, Prism::LocalVariableTargetNode
          node.compact_child_nodes.each { |child| visit(child, scope) }
          scope.update_local(node.name, DYNAMIC)
        when Prism::IfNode, Prism::UnlessNode, Prism::CaseNode, Prism::WhileNode,
             Prism::UntilNode, Prism::AndNode, Prism::OrNode
          # A branch may never run. Do not leak a possible assignment into
          # another branch or a later expectation.
          node.compact_child_nodes.each do |child|
            branch = scope.child
            visit(child, branch)
            branch.locals.each_key { |name| scope.update_local(name, DYNAMIC) }
          end
        else
          node.compact_child_nodes.each { |child| visit(child, scope) }
        end
      end

      def visit_statements(node, scope)
        register_examples(node, scope) if scope.extended && !@inside_shared
        pre_register_lets(node, scope)
        node.body.each do |statement|
          if scope.depth.positive? && (statement.is_a?(Prism::IfNode) || statement.is_a?(Prism::UnlessNode))
            condition = literal_condition(statement.predicate, scope)
            unless condition.equal?(DYNAMIC)
              positive = statement.is_a?(Prism::IfNode)
              alternative = positive ? statement.subsequent : statement.else_clause
              selected = condition == positive ? statement.statements : alternative
              return if selected.is_a?(Prism::StatementsNode) && selected.body.first.is_a?(Prism::NextNode)

              visit(selected, scope)
              next
            end
          end
          visit(statement, scope)
        end
      end

      # Match simple iteration filters without dispatching a spec method.
      def literal_condition(node, scope)
        return DYNAMIC unless node.is_a?(Prism::CallNode) && node.block.nil? &&
                              %i[include? == !=].include?(node.name) && node.arguments&.arguments&.one?

        left = SpecExpansion.resolve(node.receiver, scope)
        right = SpecExpansion.resolve(node.arguments.arguments.first, scope)
        return DYNAMIC if left.equal?(DYNAMIC) || right.equal?(DYNAMIC)

        case node.name
        when :include? then left.is_a?(Array) ? left.include?(right) : DYNAMIC
        when :== then left == right
        when :!= then left != right
        end
      end

      def pre_register_lets(node, scope)
        node.body.each do |statement|
          next unless statement.is_a?(Prism::CallNode)
          next unless %i[let let!].include?(statement.name)
          next unless statement.receiver.nil? && statement.block.is_a?(Prism::BlockNode)

          name = let_name(statement.arguments&.arguments)
          next unless name

          scope.register_let(name, LetDef.new(body: statement.block.body, scope: scope))
        end
      end

      def let_name(arguments)
        return nil unless arguments.is_a?(Array) && arguments.length == 1

        argument = arguments.first
        name = case argument
               when Prism::SymbolNode, Prism::StringNode then argument.unescaped
               else return nil
               end
        return nil unless name.match?(/\A[a-zA-Z_]\w*[!?]?\z/)

        name.to_sym
      end

      # Only direct, unambiguous declarations in a lexical ancestor qualify.
      # Nested includes are deliberately unsupported, including indirect cycles.
      MAX_SHARED_NODES = 100_000
      DECLARATIONS = %i[shared_examples shared_examples_for].freeze
      INCLUSIONS = %i[it_behaves_like include_examples it_should_behave_like].freeze

      def shared_name(call)
        key = call.arguments&.arguments&.first
        key.unescaped if key.is_a?(Prism::StringNode)
      end

      def register_examples(statements, scope)
        statements.body.each do |call|
          next unless call.is_a?(Prism::CallNode) && !call.receiver && DECLARATIONS.include?(call.name)

          name = shared_name(call)
          next unless name

          valid = call.arguments.arguments.one? && call.block.is_a?(Prism::BlockNode)
          scope.shared[name] = valid && !scope.shared.key?(name) ? call.block : nil
        end
      end

      def expand_examples(node, scope)
        return if @inside_shared || node.block || @shared_calls >= MAX_BINDING_COMBINATIONS
        return if @shared_nodes >= MAX_SHARED_NODES || scope.depth >= MAX_EACH_DEPTH

        name = shared_name(node)
        return unless name

        owner = scope
        owners = []
        while owner
          owners << owner if owner.shared.key?(name)
          owner = owner.parent
        end
        return unless owners.one?

        block = owners.first.shared[name]
        return unless block && block.location.start_offset < node.location.start_offset

        params = SpecExpansion.simple_block_params(block)
        args = node.arguments.arguments.drop(1)
        return unless params && params.size == args.size && params.uniq == params
        return if args.any? { |arg| arg.is_a?(Prism::KeywordHashNode) }

        values = args.map { |arg| SpecExpansion.resolve(arg, scope) }
        return if values.any? { |value| value.equal?(DYNAMIC) }

        @shared_calls += 1
        @inside_shared = true
        begin
          # Ruby locals close over the declaration. RSpec lets come from
          # the including context, which may override outer settings.
          bindings = params.zip(values).to_h
          expansion = owners.first.child(bindings, depth: scope.depth + 1,
                                         combination_count: scope.combination_count)
          context = scope
          until context.equal?(owners.first)
            context.lets.each { |key, value| expansion.lets[key] ||= value }
            context = context.parent
          end
          visit(block.body, expansion)
        ensure
          @inside_shared = false
        end
      end

      def visit_call(node, scope)
        if scope.extended && !node.receiver
          return if DECLARATIONS.include?(node.name)

          expand_examples(node, scope) if INCLUSIONS.include?(node.name)
        end
        if node.name == :each && node.receiver && node.block.is_a?(Prism::BlockNode) &&
           (node.arguments.nil? || node.arguments.arguments.empty?)
          visit_each(node, scope)
          return
        end

        visit(node.receiver, scope)
        visit(node.arguments, scope)
        visit(node.block, scope)
        if node.receiver.is_a?(Prism::LocalVariableReadNode) &&
           (node.name.end_with?("!") || node.attribute_write? || %i[<< push pop shift unshift clear concat replace delete append prepend].include?(node.name))
          scope.update_local(node.receiver.name, DYNAMIC)
        end
      end

      def visit_block(block, scope)
        bindings = dynamic_bindings(block)
        child = scope.child(bindings)
        visit(block.body, child)
      end

      def visit_each(node, scope)
        visit(node.receiver, scope)

        block = node.block
        params = SpecExpansion.simple_block_params(block)
        receiver = SpecExpansion.resolve(node.receiver, scope)
        items = each_items(receiver, params)
        if items &&
           scope.depth < SpecExpansion::MAX_EACH_DEPTH &&
           items.length <= SpecExpansion::MAX_EACH_ITEMS &&
           scope.combination_count * [items.length, 1].max <= SpecExpansion::MAX_BINDING_COMBINATIONS
          items.each do |element|
            bindings = SpecExpansion.bind_each_element(element, params)
            child = scope.child(
              bindings, depth: scope.depth + 1,
              combination_count: scope.combination_count * items.length
            )
            visit(block.body, child)
          end
        else
          child = scope.child(dynamic_bindings(block), depth: scope.depth + 1)
          visit(block.body, child)
        end
      end

      def each_items(receiver, params)
        return nil unless params
        return nil unless receiver.is_a?(Array) || receiver.is_a?(Hash)
        return nil if receiver.length > SpecExpansion::MAX_EACH_ITEMS

        if receiver.is_a?(Hash)
          receiver.map { |key, value| [key, value] }
        else
          receiver
        end
      end

      def dynamic_bindings(block)
        SpecExpansion.block_parameter_names(block).to_h { |name| [name, SpecExpansion::DYNAMIC] }
      end
    end
  end
end
