# RSpec test pyramid

### Layers 1 + 2 — synthesis tests (zero cloud cost)

Tests assert against the **rendered Terraform JSON**, not against a Ruby
resource array. The API is `Pangea::Testing::SynthesisTestHelpers`
(`pangea-core/lib/pangea/testing/synthesis_test_helpers.rb`):
`create_synthesizer`, `normalize_synthesis`, `validate_terraform_structure`,
`validate_resource_structure`, `validate_resource_attributes`,
`validate_dependency_ordering`.

```ruby
# pangea-architectures/spec/architectures/state_backend_spec.rb
RSpec.describe Pangea::Architectures::StateBackend do
  include Pangea::Testing::SynthesisTestHelpers

  let(:synth) { create_synthesizer }
  let(:base_config) { { bucket: 'pleme-io-tofu-state', dynamodb_table: 'pleme-io-tofu-locks' } }

  describe 'dev profile (default)' do
    let(:result) do
      described_class.build(synth, base_config)
      normalize_synthesis(synth.synthesis)
    end

    it 'produces valid Terraform JSON' do
      validate_terraform_structure(result, :resource)
    end

    it 'blocks all public access' do
      config = validate_resource_structure(result, 'aws_s3_bucket_public_access_block', 'state')
      expect(config['block_public_acls']).to eq(true)
      expect(config['block_public_policy']).to eq(true)
      expect(config['ignore_public_acls']).to eq(true)
      expect(config['restrict_public_buckets']).to eq(true)
    end

    it 'does NOT create versioning (cost optimization)' do
      expect(result.dig('resource', 'aws_s3_bucket_versioning')).to be_nil
    end
  end
end
```

Assert absence with `result.dig('resource', '<tf_type>')` being `nil`; assert
presence and attributes with `validate_resource_structure(result, '<tf_type>',
'<name>')`, which returns the resource's config hash (string keys).

> **There are no `include_resource_of_type` / `find_by_type` matchers.**
> Verified 2026-07-27: zero occurrences anywhere in the pleme-io tree, and no
> `RSpec::Matchers.define` in pangea-core / pangea-architectures / pangea-aws.
> Earlier revisions of this skill — and `substrate/docs/adding-an-architecture.md`
> line 174 — show them. That example code does not run.

## InSpec verification (layer 3)

InSpec profiles are **standalone repos with a top-level `controls/`**
(`inspec-aws-k3s`, `inspec-secure-vpc`, `inspec-k3s-cis`,
`inspec-nixos-baseline`, `inspec-akeyless`), or generated flat under
`pangea-architectures/lib/pangea/architectures/generated/inspec/`. There is
no `inspec/controls/` directory anywhere in the fleet.

```ruby
# inspec-aws-k3s/controls/s3_etcd_bucket.rb — real, verified
describe aws_s3_bucket(bucket_name: input('bucket_name')) do
  it { should exist }
  it { should have_versioning_enabled }
  it { should have_default_encryption_enabled }
  it { should_not be_public }
end
```

> **Verified in use:** `aws_s3_bucket`, `have_versioning_enabled`,
> `have_default_encryption_enabled`, `should_not be_public`.
> **Not used anywhere in the fleet** (do not copy from an older revision of
> this skill): `aws_kms_key`, `aws_dynamodb_table`,
> `billing_mode_summary.billing_mode`. They may exist upstream in
> inspec-aws, but no pleme-io profile exercises them, so they are unproven
> here.

Use the `inspec-akeyless` resource pack for Akeyless-specific verification
(7 custom resources under `libraries/`).
