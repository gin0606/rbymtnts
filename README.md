# rbymtnts

Mutation testing for Ruby. Under early development; not usable yet.

## Development

Requires Ruby 3.3 or later and [mise](https://mise.jdx.dev/). The Ruby version used for development is pinned in `.tool-versions`.

```bash
mise install       # install Ruby and hk, and the Git hooks
bin/setup          # install gems and RBS signatures of dependencies
bundle exec rake   # run tests, Standard and Steep
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
