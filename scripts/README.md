# Benchmark tooling

End-to-end and sampling benchmarks live in the `.justfile`:

```
just bench        # hyperfine over the big fixtures in fixtures/benchmarks/
just profile      # macOS `sample` of the release binary on a big fixture
```

In-crate micro-benchmarks (chunk sizing, memory budget internals, file
processors) run with `cargo bench` — see `benches/`.

The fixture files in `fixtures/benchmarks/` are gitignored; generate them
locally with `generate_test_data.py`. Historical optimization results are in
`docs/`.
