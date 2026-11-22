defmodule Dobro.Spec.AdapterResolveTest do
  use ExUnit.Case, async: true

  defmodule ResolvePort do
    use Dobro.Spec.Port

    @callback run() :: :ok
    @optional_callbacks run: 0
  end

  defmodule PlainAdapter do
    use Dobro.Spec.Adapter, port: ResolvePort
  end

  defmodule TaggedAdapter do
    use Dobro.Spec.Adapter, ports: [ResolvePort], port_for: [{ResolvePort, [tag: :tagged]}]
  end

  defmodule ResolveRegistry do
    use Dobro.Spec.AdapterRegistry

    register PlainAdapter
    register TaggedAdapter
  end

  setup do
    app = Dobro.Config.otp_app()
    Application.put_env(app, ResolvePort, some: :setting)
    on_exit(fn -> Application.delete_env(app, ResolvePort) end)
  end

  test "the caller's for: still picks the adapter when the app configures the port" do
    assert ResolveRegistry.resolve!(ResolvePort, for: [tag: :tagged]) == TaggedAdapter
    assert ResolveRegistry.resolve!(ResolvePort) == PlainAdapter
  end
end
