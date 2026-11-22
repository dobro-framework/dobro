ExUnit.start()

# Routes need an authorizer; tests allow every actor unless they set one.
Application.put_env(:dobro_cqrs, :authorizer, Dobro.App.Authorizer.AllowAll)
Application.put_env(:tesla, :adapter, Tesla.Mock)
