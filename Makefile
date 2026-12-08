.PHONY: install
install:
	bundle install

.PHONY: test
test: install
	bundle exec rspec

.PHONY: bang-diff
bang-diff: export BASE ?= origin/main
bang-diff: export HEAD ?= HEAD
bang-diff:
	@ruby -r ./scripts/bang_changes -e 'print BangChanges.report(*ARGV)' -- "$$BASE" "$$HEAD"
