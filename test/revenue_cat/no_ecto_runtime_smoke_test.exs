defmodule RevenueCat.NoEctoRuntimeSmokeTest do
  use ExUnit.Case, async: false

  @tag :integration
  test "consumer runtime works without pulling Ecto and webhook fails predictably" do
    fixture_dir = Path.expand("../../fixtures/no_ecto_runtime", __DIR__)

    temp_root =
      Path.join(System.tmp_dir!(), "revenue_cat_no_ecto_#{System.unique_integer([:positive])}")

    build_path = Path.join(temp_root, "_build")
    deps_path = Path.join(temp_root, "deps")

    on_exit(fn ->
      File.rm_rf(temp_root)
    end)

    env = [
      {"MIX_ENV", "dev"},
      {"MIX_BUILD_PATH", build_path},
      {"MIX_DEPS_PATH", deps_path},
      {"MIX_NO_OPTIONAL_DEPS", "1"}
    ]

    {deps_output, deps_status} =
      System.cmd("mix", ["deps.get"],
        cd: fixture_dir,
        env: env,
        stderr_to_stdout: true
      )

    assert deps_status == 0, "mix deps.get failed:\n#{deps_output}"

    {output, status} =
      System.cmd("mix", ["run", "smoke.exs"],
        cd: fixture_dir,
        env: env,
        stderr_to_stdout: true
      )

    assert status == 0, "no-Ecto smoke failed:\n#{output}"
    assert output =~ "ECTO_AVAILABLE=false"
    assert output =~ "NO_ECTO_RUNTIME_SMOKE_OK"
  end
end
