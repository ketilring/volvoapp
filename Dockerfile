# VolvoSoc.Proxy container image. Build from the repository root:
#   docker build -t volvosoc-proxy .
FROM mcr.microsoft.com/dotnet/sdk:11.0 AS build
WORKDIR /src
COPY src/VolvoSoc.Core/VolvoSoc.Core.csproj src/VolvoSoc.Core/
COPY src/VolvoSoc.Proxy/VolvoSoc.Proxy.csproj src/VolvoSoc.Proxy/
RUN dotnet restore src/VolvoSoc.Proxy/VolvoSoc.Proxy.csproj
COPY src/VolvoSoc.Core/ src/VolvoSoc.Core/
COPY src/VolvoSoc.Proxy/ src/VolvoSoc.Proxy/
RUN dotnet publish src/VolvoSoc.Proxy/VolvoSoc.Proxy.csproj -c Release -o /app --no-restore

FROM mcr.microsoft.com/dotnet/aspnet:11.0
WORKDIR /app
COPY --from=build /app .
# Tokens live on a persistent volume (Azure Files) mounted at /data.
ARG GIT_SHA=""
ARG BUILD_NUMBER=""
ENV GIT_SHA=$GIT_SHA \
    BUILD_NUMBER=$BUILD_NUMBER \
    ASPNETCORE_HTTP_PORTS=8080 \
    Volvo__TokenPath=/data/tokens.json
EXPOSE 8080
USER $APP_UID
ENTRYPOINT ["dotnet", "VolvoSoc.Proxy.dll"]
