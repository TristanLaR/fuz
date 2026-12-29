# frozen_string_literal: true

require "fileutils"

# A small bookshop application for the full extension benchmark. The sources
# are linter inputs only: they are never loaded, and their gems need not be
# installed. Many plugin rules only run on conventional paths, so the layout
# matters as much as the deliberately imperfect code.
module MixedProject
  module_function

  # Write the project below dir. Return the sorted relative paths to inspect,
  # which leave out the supporting files.
  def install(dir)
    SAMPLES.merge(SUPPORTING_FILES).each do |path, source|
      dest = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(dest))
      File.write(dest, source)
    end
    SAMPLES.keys.sort
  end

  APPLICATION = {
    "app/models/review.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class Review < ApplicationRecord
        belongs_to :book
        has_many :comments, dependent: :destroy

        after_save { audit }
        delegate :title, to: :book, allow_blank: true

        class << self
          def recent
            where(["created_at >= ?", 7.day.ago]).order("created_at DESC").order(:id)
          end

          def published_between(from, to)
            where(published_on: from.beginning_of_month..from.end_of_month).where(id: 1..to)
          end

          def ratings
            books = select(:book_id).map(&:book_id)
            ids = Review.all.map { |review| review[:id] }
            pluck(:rating).uniq + books + ids
          end

          def authors(names)
            names.map { |name| [name, name.length] }.to_h
          end

          def first_for(book)
            where(book: book).take || where("rating > 3").order(:id).first
          end

          def visible_to(user)
            where(arel_table["*"]).where.not(user_id: user.id).select { |review| !user.muted.include?(review.id) }
          end
        end

        def summary
          body.try(:strip) || <<-TEXT.strip_heredoc
            No summary yet.
          TEXT
        end

        def self.columns_report
          connection.select_all(Review.arel_table[Arel.star].to_sql)
        end

        def role_label
          "admin".inquiry.admin? ? "Staff" : Time.zone.now.to_formatted_s(:db)
        end

        def expires_at
          Time.current - 3.days
        end

        def publish(notify: false)
          with_lock do
            Rails.logger.debug("Publishing #{book.title}")
            update_attributes(published_on: Date.current)
          end
          starts_at = created_at&.to_date.blank?
          book.name.starts_with?("The") || starts_at
        end
      end
    RUBY
    "app/controllers/reviews_controller.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class ReviewsController < ApplicationController
        before_action :require_login, except: :index

        def index
          reviews = Review.where(book_id: params[:book_id])
          flash[:notice] = "Showing reviews"
          render json: reviews, status: 200
        end

        def update
          review = Review.find(params[:id])
          if review.update(review_params)
            render json: review, status: :no_content
          else
            render json: review.errors, status: :unprocessable_entity
          end
        end

        def destroy
          Review.find(params[:id]).destroy
          redirect_to request.referrer || root_path
          head :payload_too_large if request.content_length.to_i > 1_000
        end

        private

        def require_login
          redirect_to login_path unless current_user
        end

        def current_user
          @current_user ||= User.find_by(id: session[:user_id])
        end

        def review_params
          params.require(:review).permit(:rating, :body)
        end
      end
    RUBY
    "app/models/application_record.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class ApplicationRecord < ActiveRecord::Base
        self.abstract_class = true
      end
    RUBY
    "app/models/user.rb" => <<~'RUBY',
      class User < ApplicationRecord
        self.table_name = "users"
        self.ignored_columns = [:legacy_token]

        after_commit :sync_profile
        before_validation :normalize_email
        after_create_commit :send_welcome
        after_update_commit :send_welcome

        belongs_to :account, foreign_key: :account_id
        has_one :profile
        has_many :books, class_name: Book, foreign_key: "author_id"
        has_many :reviews, dependent: :destroy
        has_many :reviews, dependent: :nullify
        has_and_belongs_to_many :groups

        validates_presence_of :name
        validates :account, presence: true
        validates :email, uniqueness: true, length: { maximum: 80 }, allow_nil: true, allow_blank: true
        validates :age, numericality: { message: "must be a number" }

        enum :status, [:active, :archived, :active]
        enum role: { reader: 0, editor: 1 }

        default_scope -> { order(:name) }
        scope :recent, where(created_at: 1.week.ago..Time.now)
        scope :adults, -> { where("age >= ?", 18) }
        scope :grown_up, -> { where("age >= ?", 18) }

        attribute :confirmed_at, :datetime, default: Time.zone.now
        delegate :city, to: :profile, allow_nil: true
        EXPIRES_AT = 2.weeks.from_now

        def self.lookup(email, id)
          where(email: email).first || find_by_email(email) || where(id: id).take!
        end

        def self.unassigned
          left_joins(:books).where(books: { id: nil }).where("users.archived_at IS NULL")
        end

        def self.export
          User.all.where("name != ?", "guest").each do |user|
            puts user.read_attribute(:name)
          end
          all.map(&:email)
        end

        def self.emails_by_id(users)
          users.map { |user| [user.id, user.email] }.to_h
          users.each_with_object({}) { |user, result| result[user.id] = user }
        end

        def name=(value)
          write_attribute(:name, value.to_s.strip)
        end

        def save
          touch if persisted?
          super
        end

        def display_name
          name.present? ? name : "Anonymous"
        end

        def nickname
          read_attribute(:nickname) || name.try!(:strip)
        end

        def missing_name?
          name.nil? || name.empty?
        end

        def city_name
          profile && profile.city
        end

        def archive!
          transaction do
            return if archived_at?

            update_attribute(:archived_at, Time.now)
            books.update_all(archived: true)
          end
          errors[:base] << "Already archived" if archived_at.to_date == Date.today
        end

        def badge
          content_tag(:strong, name) + "<br>".html_safe
        end

        def admin?
          return true if role == "admin"
          return false
        end

        private

        def normalize_email
          self.email = email.try(:downcase)
        end
      end
    RUBY
    "app/models/book.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class Book < ActiveRecord::Base
        belongs_to :author, class_name: "User", inverse_of: :books, required: true
        has_many :reviews, inverse_of: :book, dependent: :destroy

        validates :isbn, uniqueness: { scope: :edition }
        validates_length_of :title, maximum: 120

        def self.catalogue(ids, since)
          rows = where("author_id IN (?)", ids).where("published_on > ?", since)
          rows = rows.where.not(archived: true, hidden: true)
          rows.order(:title).pluck(:title).uniq
          rows.where(author_id: User.active.pluck(:id)).pluck(:isbn).first
        end

        def self.available?(isbn)
          where(isbn: isbn).exists? && !where(isbn: isbn).first.nil?
        end

        def self.ranking
          connection.execute(<<-SQL)
            SELECT books.id, COUNT(reviews.id)
            FROM books
            LEFT JOIN reviews ON reviews.book_id = books.id
            GROUP BY books.id
          SQL
        end

        def price_label(currency: "CAD", precision: 2)
          formatted = "%.#{precision}f" % price
          "#{currency} " + formatted
        end

        def discount(customer)
          if customer.loyal?
            if price > 100
              0.2
            else
              0.1
            end
          elsif customer.new_record?
            0.05
          else
            0
          end
        end
      end
    RUBY
    "app/controllers/application_controller.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class ApplicationController < ActionController::Base
        before_action :set_locale
        skip_before_action :verify_authenticity_token, only: :create, if: :trusted?
        rescue_from ActiveRecord::RecordNotFound, with: :not_found

        private

        def set_locale
          I18n.locale = params[:locale] || I18n.default_locale
        end

        def not_found
          render json: { error: "missing" }, status: 404
        end

        def trusted?
          request.referer =~ /\Ahttps:\/\/example\.com/
        end
      end
    RUBY
    "app/controllers/users_controller.rb" => <<~'RUBY',
      class UsersController < ActionController::Base
        before_action :load_user, only: [:show, :archive]
        after_filter :record_visit

        def show
          render plain: "OK", status: 200
        end

        def index
          @users = User.where(active: true).order("name")
          @current ||= User.find_by(id: session[:user_id])
          respond_to do |format|
            format.html
            format.json { render :json => @users, :status => :ok }
          end
        end

        def create
          @user = User.new(params.require(:user).permit(:name, :email))
          if @user.save
            flash[:notice] = t("users.create.success")
            redirect_to @user, notice: "Welcome!"
          else
            flash[:alert] = "Invalid user"
            render :new, status: :unprocessable_entity
          end
        end

        def archive
          @user.archive!
          redirect_back(fallback_location: users_path)
        rescue => e
          logger.debug "Could not archive #{@user.id}: #{e}"
          head 500
        end

        def preview
          render inline: "<%= @user.name %>"
        end

        def version
          render text: "1.0", content_type: "text/plain"
          exit
        end

        def account_name
          account.name
        end

        def load_user
          @user = User.find_by_id(params[:id])
        end
      end
    RUBY
    "app/helpers/application_helper.rb" => <<~'RUBY',
      # frozen_string_literal: true

      module ApplicationHelper
        def page_title
          [@title, "Bookshop"].reject(&:blank?).join(" - ")
        end

        def external_link(label, url)
          link_to label, url, target: "_blank"
        end

        def markdown(text)
          raw(text.gsub("\n", " "))
        end

        def feature_enabled?
          ENV["FEATURE_SEARCH"] == "1" || Rails.env == "development" || Rails.env.staging?
        end

        def local?
          Rails.env.development? || Rails.env.test?
        end

        def localized(date)
          I18n.localize(date) + I18n.translate(:"books.published") + date.to_s(:long)
        end

        def logo_path
          Rails.root.join("public", "images/logo.png").to_s
        end

        def theme_files
          Dir.glob(Rails.root.join("config", "themes", "*.yml"))
        end

        def theme
          File.read(Rails.root.join("config").join("theme.yml"))
        end
      end
    RUBY
    "app/mailers/application_mailer.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class ApplicationMailer < ActionMailer::Base
        default from: "shop@example.com"
      end
    RUBY
    "app/mailers/notice_mailer.rb" => <<~'RUBY',
      class NoticeMailer < ActionMailer::Base
        before_action :load_user, only: [:overdue, :missing]
        default :from => 'notices@example.com'

        def overdue(user, book)
          @user, @book = user, book
          mail(to: user.email, subject: "Your book is overdue")
        end
      end

      class Digest < ApplicationMailer
        def weekly(users)
          users.each { |user| mail to: user.email, subject: default_i18n_subject }
        end
      end
    RUBY
    "app/jobs/import_job.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class ImportJob < ActiveJob::Base
        queue_as :default

        @imported = {}

        class << self
          attr_accessor :last_run
        end

        cattr_accessor :batch_size

        def self.remember(key, value)
          @imported[key] = value
        end

        def self.lock
          @lock ||= Mutex.new
        end

        def perform(path)
          Thread.new { warm_cache }
          Dir.chdir("tmp") do
            File.open(path).each_line { |line| import(line) }
          end
          self.class.last_run = Time.now
        end

        private

        def import(line)
          name, email = line.split(",")
          return unless email.present? && !email.blank?

          User.create(name: name, email: email)
        rescue StandardError
          nil
        end
      end
    RUBY
    "app/middleware/request_counter.rb" => <<~'RUBY'
      # frozen_string_literal: true

      class RequestCounter
        def initialize(app)
          @app = app
          @count = 0
        end

        def call(env)
          @count += 1
          @started_at = Time.now
          @app.call(env)
        end
      end
    RUBY
  }.freeze

  TOOLING = {
    "db/migrate/20200104000000_change_reviews.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class ChangeReviews < ActiveRecord::Migration[8.0]
        def change
          add_column :reviews, :body, :text
          add_column :reviews, :rating, :integer, default: 0
          change_table :books do |t|
            t.string :language
            t.integer :pages
          end
          add_index :reviews, :rating
        end
      end
    RUBY
    "lib/bookshop/importer.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "bigdecimal"
      require "ostruct"
      require "uri"

      module Bookshop
        # Turns supplier feeds into plain rows, one line at a time.
        class Importer
          SEPARATOR = ";"
          ROW = Struct.new(:title, :price)

          def initialize(feed, &progress)
            @feed = feed
            @progress = progress
            @buffer = String.new
          end

          def call(&block)
            block.call(@feed) if block
            rows = @feed.lines.map { |line| parse(line) }
            rows.map(&:strip).map(&:upcase)
            rows.sort { |a, b| b <=> a }
            rows.sort { |a, b| a.title <=> b.title }
            rows.map { |row| row.split(",") }.flatten(1)
          end

          def parse(line)
            line = line.sub(/\Asku-/, "").sub(/-draft\z/, "").sub("isbn:", "")
            line = line.gsub(/\s+/, " ").gsub(/a/, "b")
            line = line[4..-1] if line.start_with?("new-") || line.start_with?("old-")
            line = line.chomp("!") if line.match?(/!\z/) or line =~ /\?\z/
            fields = line.split(/;/)
            fields.first.chars.first + fields.last.chars[0..2].join
          end

          def price(value)
            BigDecimal(value.to_s).round(2) + BigDecimal("12".to_i)
          end

          def supplier(url)
            URI::Parser.new.parse(url).host.casecmp("example.com").zero?
          end

          def totals(rows)
            rows.map(&:price).sum + rows.reduce(:+) + [1, 2, 3].size + rows.to_a.count
          end

          def known?(row)
            /#{SEPARATOR}/.match?(row.title) && [1, 2].any? { |price| price == row.price } &&
            (1..100).include?(row.price) && rows_by_title.keys.include?(row.title)
          end

          def source
            File.read(@feed).lines.each { |line| @buffer << line }
            IO.readlines(@feed).first
            caller.first
          end

          def bytes(text)
            text.bytes.size + text.squeeze(" ").length
          end

          def shared?(klass)
            klass.ancestors.include?(Enumerable) && klass.send("respond_to?", :each)
          end

          def format_row(row)
            row.each_with_index do |field, index|
              if index.zero?
                next
              elsif field.nil?
                break
              end

              printf("%s=%d\n", field, index)
            end
            OpenStruct.new(title: row[0], price: row[1])
          end

          def checksum(row)
            row.title.unpack("C*").inject(:+) % 255
          rescue NoMethodError, StandardError => e
            warn e.message
            retry if (attempts = attempts.to_i + 1) < 3
          end

          def method_missing(name, *args)
            name.to_s.end_with?("=") ? instance_variable_set("@#{name}", args.first) : super
          end

          def kind(row)
            case row
            in { title: String => title, price: } if price > 10
              title
            in [first, *]
              first
            else
              :unknown
            end
          end

          remove_method :kind
          def kind(_row) = :book
        end
      end
    RUBY
    "features/step_definitions/book_steps.rb" => <<~'RUBY',
      # frozen_string_literal: true

      Given("a book called {string}") do |title|
        @book = FactoryBot.create(:book, title: title)
      end

      When("I open its page") do
        visit "/books/#{@book.id}"
        find("a", visible: true).click
      end

      Then("I see {string}") do |text|
        expect(page).to have_no_css("h1", text: text, visible: :all)
        expect(page.has_css?("h1")).to be(true)
      end
    RUBY
    "Gemfile" => <<~'RUBY',
      source "https://rubygems.org"

      gemspec

      gem "rails", "~> 8.0"
      gem "puma"
      gem "bootsnap", require: false
      gem 'puma'
      gem "books", git: "https://github.com/example/books.git"

      group :test do
        gem "rspec-rails"
        gem "capybara"
      end

      group :test do
        gem "factory_bot_rails"
      end
    RUBY
    "sweep.gemspec" => <<~'RUBY',
      Gem::Specification.new do |spec|
        spec.name = "bookshop"
        spec.version = "0.1.0"
        spec.authors = ["Example Author"]
        spec.summary = "A synthetic bookshop"
        spec.date = Time.now.strftime("%Y-%m-%d")
        spec.required_ruby_version = ">= 3.1"
        spec.files = `git ls-files`.split("\n")
        spec.test_files = Dir["test/**/*"]
        spec.add_dependency "rails", ">= 7.0"
        spec.add_dependency "puma"
        spec.add_dependency "bcrypt", "~> 3.1"
        spec.add_development_dependency "rspec"
        spec.metadata = { "source_code_uri" => "https://example.com/books" }
      end
    RUBY
    "Rakefile" => <<~'RUBY',
      require_relative "config/application"

      Rails.application.load_tasks

      task :default => [:spec, :test]

      namespace :books do
        task :count do
          puts Book.count
        end

        desc "Rebuild the search index"
        task reindex: :environment do
          def index_name
            "books-#{Rails.env}"
          end

          class Indexer
            def run; end
          end

          Indexer.new.run
        end
      end

      namespace :books do
        desc "Count the books again"
        task :count do
          sh "wc -l books.csv"
        end
      end
    RUBY
    "lib/tasks/reports.rake" => <<~'RUBY',
      # frozen_string_literal: true

      namespace :reports do
        desc "Email the weekly report"
        task :weekly, [:date] do |_task, args|
          date = Date.parse(args[:date]) || Date.today
          User.find_each { |user| Digest.weekly(user, date).deliver_now }
        end

        task cleanup: :environment do
          Report.where("created_at < ?", 30.days.ago).delete_all
        end
      end
    RUBY
    "config/routes.rb" => <<~'RUBY',
      Rails.application.routes.draw do
        root to: "books#index"

        resources :users, only: [:index, :show, :create] do
          member do
            post :archive
          end
        end

        match "/search", to: "books#search"
        match "/about", to: "pages#about", via: :get
        get "/help", "/support", to: "pages#help"
        get "/docs/:page" => "pages#docs", :constraints => { page: /[a-z]+/ }

        namespace :admin do
          resources :books, except: %i[destroy]
        end
      end
    RUBY
    "config/initializers/bookshop.rb" => <<~'RUBY',
      # Be sure to restart your server when you modify this file.

      ActionMailer::Base.delivery_method = :smtp
      ActiveRecord::Base.include(Searchable)

      Rails.application.configure do
        config.x.api_key = ENV["BOOKS_API_KEY"]
        config.x.timeout = ENV.fetch("BOOKS_TIMEOUT") { 30 }
        config.x.cache_until = Time.now + 1.day
      end

      ENV["BOOKS_REGION"] = "ca"
      $catalogue = {}
      p "Bookshop configured"
    RUBY
    "db/migrate/20200102000000_create_users.rb" => <<~'RUBY',
      class CreateUser < ActiveRecord::Migration[8.0]
        def change
          create_table :users do |t|
            t.string :name
            t.string :email
            t.boolean :subscribed
            t.integer :save
            t.references :account, index: true
          end

          add_column :users, :age, :integer, null: false
          add_column :users, :status, :string, index: true
          change_table :books do |t|
            t.remove :subtitle
          end
          remove_column :users, :nickname
          execute "UPDATE users SET age = 18"
        end
      end
    RUBY
    "db/migrate/20200103000000_backfill_users.rb" => <<~'RUBY',
      # frozen_string_literal: true

      class BackfillUsers < ActiveRecord::Migration[8.0]
        class User < ApplicationRecord
        end

        def up
          User.update_all(subscribed: false)
          change_column_null :users, :subscribed, false
          drop_table :old_users
          puts "Backfilled users"
        end
      end
    RUBY
    "lib/bookshop/catalogue.rb" => <<~'RUBY'
      # frozen_string_literal: true

      require 'set'
      require "json"

      module Bookshop
        # Search and reporting over an in-memory list of books.
        class Catalogue
          include Enumerable
          attr_reader :books

          GENRES = %w[fiction history science]
          SETTINGS = { :limit => 10, "page" => 1 }

          def initialize(books, options = {})
            @books = books
            @options = SETTINGS.merge(options)
          end

          def each(&block)
            return to_enum(:each) unless block_given?

            books.each { |book| block.call(book) }
          end

          def titles
            books.map { |book| book.title }.compact
          end

          def authors
            books.map(&:authors).flatten.uniq.sort { |a, b| a <=> b }
          end

          def newest
            books.sort { |a, b| b.published_on <=> a.published_on }.first
          end

          def cheapest
            books.sort_by(&:price).first
          end

          def find_isbn(isbn)
            books.select { |book| book.isbn == isbn }.first
          end

          def in_stock
            books.select { |book| book.stock > 0 }.count
          end

          def total
            books.inject(0) { |sum, book| sum + book.price }
          end

          def last_titles
            titles.reverse.each { |title| $stdout.puts title }
            titles.reverse.first(3)
          end

          def slug(title)
            title.gsub(" ", "-").gsub(/[^a-z-]/i, "").downcase
          end

          def matches?(title, query)
            if title =~ /#{Regexp.escape(query)}/i
              true
            elsif title.match(/\Athe /) || title.start_with?("A ") || title.start_with?("An ")
              title.downcase == query.downcase
            else
              false
            end
          end

          def known_genre?(genre)
            %w[fiction history science].include?(genre) or SETTINGS.keys.include?(genre)
          end

          def genres(names)
            names.each do |name|
              return name if ["poetry", "drama"].include?(name)
            end
            nil
          end

          def merge(extra)
            merged = {}
            merged.merge!(books: books)
            merged[:extra] = extra.to_json
            merged
          end

          def timed
            started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            result = yield
            elapsed = Time.now.to_f - started
            unused = elapsed.round(2)
            result
          end

          def load(path)
            data = JSON.parse(File.open(path).read, symbolize_names: true)
            data.fetch(:books, []).each_with_index do |row, index|
              next if row[:title].nil?
              @books << row.merge(position: index)
            end
          rescue Exception => error
            raise ArgumentError.new("Cannot load #{path}: #{error.message}")
          ensure
            data = nil
          end

          def placeholder
            blanks = 3.times.map { "blank" }
            blanks.each_with_index.to_a.map { |value, index| "#{value}#{index}" }.join
          end

          def ==(other)
            other.class == self.class and other.books == books
          end

          protected

          def stock_level(count)
            case
            when count == 0 then :empty
            when count < 5 then :low
            else :ok
            end
          end
        end
      end
    RUBY
  }.freeze

  SPECS = {
    "spec/models/review_spec.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "rails_helper"

      RSpec.describe Review, "validations" do
        subject(:review) { build("review", book: book) }

        let("book") { build_stubbed(:book) }
        let(:bookTitle) { "Dune" }
        let(:notifier) { instance_double("Notifier") }
        let(:first_reader) { build(:user) }
        let(:reader) { expect(book).to be_present }

        def helper; end
        before { allow(notifier).to receive(:call).and_return(true) }
        before(:all) { @store = {} }

        before do
          allow(notifier).to receive(:deliver) { true }
          allow(notifier).to receive(:status).and_return(:ok)
          allow(notifier).to receive(:queue).and_return("mail")
          allow(book).to receive_message_chain(:author, :name)
          expect(review).not_to be_nil
        end

        around { |example| Bookshop.with_clock { example } }
        it { is_expected.to be_valid }
        it("  is described   oddly ") { expect(review).to_not be_nil }

        it "" do
          expect(review.rating).to be
          expect(review.rating).to be == 5
          expect(review.comments).to eq([])
          expect(review.rating).to be_a_kind_of(Integer)
          expect(review.comments).to contain_exactly(*book.reviews)
          expect(review).to eq(review)
        end

        it "stays quiet" do
          expect(notifier).to receive(:call).never
          expect(notifier).to receive(:deliver).with("a").and_return(1)
          expect { review.publish }.to output("").to_stdout
          expect { review.publish }.to output.to_stderr
          expect(review.valid?).to be(true)
          expect(review.body).to match(/great/)
          expect(review.publish)
          expect(review.published?) == true
          is_expected { be_valid }
        end

        it "yields each comment" do
          expect { |probe| review.each_comment(&probe) }.to yield_control
          allow(review).to receive(:each_comment) { |&block| block.call(1) }
          $stdout = StringIO.new
          eq(1)
          be_nil
          Bookshop.send(:remove_const, :Catalogue)
        end

        context "#publish" do
          it "publishes" do
            expect(review.publish).to be_truthy
          end
        end
        context "with a rating" do
          it "publishes" do
            expect(review.publish).to be_truthy
          end
        end

        describe do
          it "skips", skip: true, js: true, aggregate_failures: true do
            skip
            expect(review.rating).to be_between(1, 5)
          end
        end

        after { @store.clear }
        let(:late_reader) { build(:user) }
        subject(:unpublished) { build(:review) }
        around(&:run)

        describe "with empty metadata", {} do
          it "compares repeated calls" do
            expect(@store).to be_empty
            expect(subject.rating).to eql(5)
            expect { subject.publish }.to(change { subject.rating })
          end
        end

        total = 5
        it "uses the local total" do
          expect(review.rating).to eq(total)
        end

        include_examples "searchable"
        include_examples "searchable"

        it "is a duplicate" do
          expect(review.comments).to include(1)
        end

        it "is also a duplicate" do
          expect(review.comments).to include(1)
        end

        specify("is valid") { is_expected.not_to be_valid }
      end
    RUBY
    "spec/rails_helper.rb" => <<~'RUBY',
      # frozen_string_literal: true

      ENV["RAILS_ENV"] ||= "test"
      require_relative "../config/environment"
      require "rspec/rails"
      require "capybara/rspec"

      RSpec.configure do |config|
        config.include FactoryBot::Syntax::Methods
        config.infer_spec_type_from_file_location!
        config.use_transactional_fixtures = true
        config.before(:suite) { Rails.application.load_seed }
        config.before :each do
          Timecop.return
        end
        config.around do |example|
          freeze_time do
            example.run
          end
        end
      end
    RUBY
    "spec/models/user_spec.rb" => <<~'RUBY',
      require "rails_helper"

      describe User, type: :model do
        let(:account) { create(:account) }
        subject { described_class.new(name: "Ada", account: account) }
        let!(:unused) { create(:user) }
        let(:book1) { build(:book) }
        let(:book2) { build(:book) }
        before { @clock = double("Clock", now: 1) }
        before { allow(subject).to receive(:touch).and_return(true) }
        after(:each) {}

        it { should be_valid }

        it "should have a name" do
          expect(subject.name).to eql("Ada")
          expect(subject.archived_at).to be(nil)
          expect(subject.books.empty?).to be_truthy
          expect(subject).not_to be_invalid
        end
        it "raises for a missing account" do
          expect { User.create!(name: "Bob") }.to raise_error
        end

        context "archived users" do
          it "archives" do
            expect(subject).to receive(:touch).exactly(1).times
            expect { subject.archive! }.to change { subject.reload.archived_at }
            expect { subject.reload }.to change(User, :count).by(0)
          end

          it "archives" do
            allow_any_instance_of(User).to receive(:save).and_return(false)
            allow(ImportJob).to receive(:perform_later)
            allow(ImportJob).to receive(:last_run).and_return { Time.now }
            subject.archive!
            expect(ImportJob).to have_received(:perform_later).once
          end
        end

        describe "#city_name" do
          context "when the profile is missing" do
            context "with an account" do
              context "without a city" do
                it "is nil" do
                  expect(subject.city_name).to eq nil
                  expect("Paris").to eq(subject.city_name)
                end
              end
            end
          end
        end

        it "has no expectations", :slow, focus: true do
          LIMIT = 3
          LIMIT.times { subject.save }
        end

        xit "is pending"

        specify do
          expect([1, 2]).to match_array([1, 2])
          expect(subject.books).to all(be_a(Book))
          [book1, book2].each { |book| expect(book).to be_valid }
        end

        it_behaves_like "searchable"
        it_should_behave_like "archivable"
      end

      describe Book do
      end
    RUBY
    "spec/controllers/users_controller_spec.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "rails_helper"

      RSpec.describe UsersController, type: :controller do
        setup { travel_to(Time.now) }

        after { travel_back }

        it "lists users" do
          get :index, format: :json
          expect(response.status).to eq(200)
          expect(JSON.parse(response.body)).to be_empty
        end

        it "creates a user" do
          post :create, { user: { name: "Ada" } }
          assert_equal 1, User.count
          expect(response).to have_http_status(302)
        end
      end
    RUBY
    "spec/requests/users_spec.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "rails_helper"

      RSpec.describe "Users", type: :request do
        let(:headers) { { "Accept" => "application/json" } }
        let!(:user) { FactoryBot.create(:user) }
        let(:avatar) { fixture_file_upload(Rails.root.join("spec/fixtures/files/avatar.png")) }

        before do
          Timecop.freeze(Time.now)
          I18n.locale = :fr
          Time.zone = "UTC"
        end

        describe "GET /users" do
          it "returns the users" do
            get users_path, headers: headers
            expect(response).to have_http_status(200)
            expect(response).to have_http_status :unprocessable_entity
            body = JSON.parse(response.body)
            expect(body.first["name"]).to eq(user.name)
          end
        end

        describe "POST /users" do
          it "creates the user and queues an import" do
            expect(ImportJob).to receive(:perform_later)
            expect do
              post users_path, params: { user: attributes_for(:user) }
            end.to change { User.count }.by(1)
            expect(user).not_to be_invalid
          end

          it "accepts an avatar" do
            post users_path, params: { user: { avatar: avatar } }
            puts response.body
            expect(response).to be_successful
          end
        end
      end
    RUBY
    "spec/features/page_spec.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "rails_helper"

      RSpec.feature "Book pages", type: :feature do
        given(:book) { create(:book) }

        background { visit book_path(book) }

        scenario "reading a book" do
          expect(current_path).to eq(book_path(book))
          expect(page.current_url).to include("/books")
          expect(page).to have_selector("h1", text: book.title)
          expect(page).to have_css("a#buy.primary")
          expect(page).not_to have_content("Sold out")
          expect(page).to have_css("button", visible: false)
          expect(page.has_link?("Back")).to be true
          expect(page).to match_style(display: "block")
          expect(find("#quantity").value).to eq("1")
        end

        scenario "buying a book" do
          find("a", text: "Buy").click
          find("#cart").find(".total")
          find(:css, "#checkout")
          all(".item").first
          first("button").click
          click_link_or_button "Pay"
          within find("form.card") do
            fill_in "Number", with: "4242"
          end
          within("#summary") { find(:xpath, "//span") }
          find("#summary").find(:xpath, "//span")
          click_on("Pay", exact_text: "Pay", colour: "red")
          find("a", class: "receipt").click
          find("button.confirm").click
          expect(find("#total").value).to eq("20")
          accept_confirm
          expect(page).to have_css(".item", minimum: 0)
          windows.last.close
          assert page.has_content?("Thank you")
          find(".receipt").native.attribute("data-id")
          sleep 1
        end
      end
    RUBY
    "spec/support/shared_examples.rb" => <<~'RUBY',
      # frozen_string_literal: true

      RSpec.shared_examples :searchable do
        it "can be searched" do
          expect(described_class).to respond_to(:search)
        end
      end

      RSpec.shared_context "with a catalogue" do
        it "has books" do
          expect(catalogue.books.size).to be > 0
        end
      end

      RSpec.shared_examples "archivable" do
        let(:archived_at) { Time.current }
      end
    RUBY
    "spec/factories/books.rb" => <<~'RUBY'
      # frozen_string_literal: true

      FactoryBot.define do
        factory "book", class: Book do
          title "The Ruby Way"
          price { 20 }
          author factory: :user
          sequence(:id) { |n| n }
          association :publisher, strategy: :build
          editor { create(:user) }

          trait :reviewed do
            after(:create) do |book|
              3.times { create(:review, book: book) }
              FactoryBot.create_list(:review, 20, book: book)
              create :review, book: book
            end
          end
        end

        factory :review, class: "Review" do
          rating { rand(1..5) }
          association :book, factory: :book
        end
      end
    RUBY
  }.freeze

  TESTS = {
    "test/models/book_test.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "test_helper"

      class BookTest < ActiveSupport::TestCase
        def test_refutations
          refute_operator @book.price, :==, 3
          refute @book == @other
          refute @book.tags.include?("draft")
          refute @book.instance_of?(User)
          refute @book.kind_of?(User)
          refute @book.title.match?(/draft/)
          refute @book.price < 0
          refute File.exist?("draft.csv")
          refute @book.respond_to?(:draft)
          refute @book.equal?(@other)
          refute_equal 0.5, @book.price
          assert @book.instance_of?(Book)
          assert @book.price != 1
        end

        def test_output
          $stdout = StringIO.new
          @book.print
          assert_equal "Dune", $stdout.string
          assert_output("", "") { @book.save }
          assert @book.title, "Dune"
          flunk "unfinished"
          assert_nil @book.draft
        end

        focus
        def test_focus
          begin
            @book.save!
          ensure
            skip("later")
          end
        end

        def test_hash
          assert_equal foo: 1, bar: @book.price
          _(@book.price).must_equal currency: "CAD"
        end

        def setup
          @book = Book.new(title: "Dune")
          @other = Book.new
        end

        class ArchivedBookTest < BookTest
          def test_nothing
          end
        end
      end

      def test_outside
        assert_equal 1, Book.count
      end
    RUBY
    "test/models/user_test.rb" => <<~'RUBY',
      require "test_helper"

      class UserTest < ActiveSupport::TestCase
        teardown { travel_back }
        def setup
          super
          @user = User.new(name: "Ada")
          assert @user
        end

        def test_name
          assert_equal @user.name, "Ada"
          assert_equal(nil, @user.email)
          assert_equal true, @user.valid?, nil
          assert @user.books.empty?
          assert @user.is_a?(User)
          assert @user.respond_to?(:archive!)
          assert ["Ada"].include?(@user.name)
          assert !@user.admin?
        end

        def test_age
          assert_equal 1.5, @user.age
          assert_not_nil @user.name
          refute_equal nil, @user.name
          refute @user.name.nil?
          assert @user.age > 18
          assert_match(/Ada/, @user.name)
          assert @user.name.match?(/Ada/)
          assert_operator @user.age, :<, 100
        end

        def test_archive
          assert_raises do
            @user.save!
            @user.archive!
          end
          assert_raises(ArgumentError, /invalid/) { @user.archive! }
          assert_nothing_raised { @user.save }
          assert true
        end

        def test_archive
          skip
          assert_equal @user, @user
        end

        def test_export
          return assert_nil(@user.email) if @user.new_record?
          assert File.exist?("users.csv")
          assert_output("") { User.export }
          _(@user.name).must_equal "Ada"
          @user.name.must_equal "Ada"
        ensure
          skip "cleanup"
        end

        def check_status
          refute_empty @user.name
          refute_match(/bob/, @user.name)
        end

        private

        def test_hidden
          refute(@user.name.empty?, "name")
        end
      end
    RUBY
    "test/controllers/users_controller_test.rb" => <<~'RUBY',
      # frozen_string_literal: true

      require "test_helper"

      class UsersControllerTest < ActionController::TestCase
        test "should get index" do
          get :index, { page: 1 }, { user_id: 1 }
          assert_response 200
          assert_equal [], JSON.parse(response.body)
          assert_equal false, response.body.nil?
        end

        test "creates a user" do
          assert_difference("User.count") do
            post :create, params: { user: { name: "Ada" } }
          end
          user = User.last
          assert_redirected_to user_path(user)
          assert_in_delta 0.0, user.age
          assert user.name == "Ada"
          assert_select "h1"
        end
      end
    RUBY
    "test/lib/catalogue.rb" => <<~'RUBY'
      # frozen_string_literal: true

      require "minitest/autorun"

      class CatalogueTest < Minitest::Test
        def test_totals
          catalogue = Bookshop::Catalogue.new([])
          assert_equal 0, catalogue.total
          assert_same catalogue.books.object_id, catalogue.books.object_id
          assert catalogue.books.equal?(catalogue.books)
          assert_includes catalogue.known_genre?("fiction"), true
          assert_silent { catalogue.titles }
        end
      end
    RUBY
  }.freeze

  # Rules read these to learn about the project, but they are not targets:
  # rubocop-rails excludes db/schema.rb itself, and the others are not Ruby.
  SUPPORTING_FILES = {
    "db/schema.rb" => <<~'RUBY',
      # This file is auto-generated from the current state of the database.

      ActiveRecord::Schema[8.0].define(version: 2020_01_03_000000) do
        create_table "books", force: :cascade do |t|
          t.string "title", null: false
          t.string "isbn"
          t.integer "edition"
          t.bigint "author_id", null: false
          t.datetime "created_at", null: false
          t.datetime "updated_at", null: false
          t.index ["author_id"], name: "index_books_on_author_id"
          t.index ["isbn", "edition"], name: "index_books_on_isbn_and_edition", unique: true
        end

        create_table "users", force: :cascade do |t|
          t.string "name"
          t.string "email"
          t.integer "age"
          t.bigint "account_id"
          t.datetime "created_at", null: false
          t.datetime "updated_at", null: false
        end
      end
    RUBY
    "config/database.yml" => <<~'YAML',
      development:
        adapter: postgresql
        database: bookshop_development
    YAML
    "Gemfile.lock" => <<~'LOCK'
      GEM
        remote: https://rubygems.org/
        specs:
          activesupport (8.0.1)
          rack (3.1.8)
          rails (8.0.1)
          railties (8.0.1)

      PLATFORMS
        ruby

      DEPENDENCIES
        rails (~> 8.0)

      BUNDLED WITH
         2.6.2
    LOCK
  }.freeze

  SAMPLES = APPLICATION.merge(TOOLING, SPECS, TESTS).freeze
end
