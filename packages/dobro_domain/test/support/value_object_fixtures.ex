defmodule Dobro.Domain.TestFixtures do
  @moduledoc false

  defmodule Tag do
    @moduledoc false
    use Dobro.Domain.ValueObject

    schema do
      field(:name, non_null(:string), required: true)
      field(:values, list_of(non_null(:string)), required: true)
    end
  end

  defmodule Consent do
    @moduledoc false
    use Dobro.Domain.ValueObject

    schema do
      field(:email, :boolean, default: false)
      field(:post, :boolean, default: false)
    end
  end

  # Value objects with their own string form (`to_string:`).
  defmodule Ref do
    @moduledoc false
    use Dobro.Domain.ValueObject, to_string: :format

    schema do
      field(:type, :string)
      field(:id, :string)
    end

    def format(%__MODULE__{type: type, id: id}), do: "#{type}:#{id}"
  end

  defmodule Formats do
    @moduledoc false
    def ref(%{type: type, id: id}), do: "#{type}/#{id}"
  end

  defmodule ElsewhereRef do
    @moduledoc false
    use Dobro.Domain.ValueObject, to_string: {Dobro.Domain.TestFixtures.Formats, :ref}

    schema do
      field(:type, :string)
      field(:id, :string)
    end
  end
end
