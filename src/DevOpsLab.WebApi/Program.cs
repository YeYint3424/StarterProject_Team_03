using System.Reflection;
using DevOpsLab.Application.Products;
using DevOpsLab.Infrastructure;
using DevOpsLab.Infrastructure.Persistence;
using DevOpsLab.WebApi.Endpoints;
using DevOpsLab.WebApi.Extensions;
using DevOpsLab.WebApi.HealthChecks;
using DevOpsLab.WebApi.Middleware;
using DevOpsLab.WebApi.Observability;
using Microsoft.EntityFrameworkCore;
using Serilog;

var builder = WebApplication.CreateBuilder(args);

builder.Host.ConfigureSerilog();

builder.Services.AddInfrastructure(builder.Configuration);
builder.Services.AddScoped<ProductService>();
builder.Services.AddApplicationHealthChecks();
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen();

var app = builder.Build();

// Schema changes are applied by the pipeline, BEFORE this version starts
// (scripts/deploy.sh runs /app/efbundle from this same image). The application
// migrates itself only on a developer's machine.
await using (var scope = app.Services.CreateAsyncScope())
{
    var dbContext = scope.ServiceProvider.GetRequiredService<AppDbContext>();
    var logger = scope.ServiceProvider.GetRequiredService<ILoggerFactory>().CreateLogger("Startup");

    if (app.Environment.IsDevelopment())
    {
        await dbContext.Database.MigrateAsync();
    }

    // Demo catalogue data: always outside Production; in Production only when
    // the environment asks for it (variable SEED_DEMO_DATA -> SeedDemoData).
    if (!app.Environment.IsProduction() || app.Configuration.GetValue<bool>("SeedDemoData"))
    {
        await DatabaseSeeder.SeedAsync(dbContext, logger);
    }
}

app.UseObservability();               // correlation id -> metrics -> request log
app.UseApplicationExceptionHandling();
app.UseChaos();

if (app.Environment.IsDevelopment())
{
    app.UseSwagger();
    app.UseSwaggerUI();
}

app.MapApplicationHealthChecks();
app.MapObservability();               // GET /metrics
app.MapProductEndpoints();

app.MapGet("/", () => Results.Ok(new
{
    service = "DevOpsLab.WebApi",
    environment = app.Environment.EnvironmentName,
    version = typeof(Program).Assembly
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?
        .InformationalVersion ?? "0.0.0",
    docs = "/swagger",
    liveness = "/healthz/live",
    readiness = "/healthz/ready"
})).ExcludeFromDescription();

app.Run();

/// <summary>Exposed so that WebApplicationFactory can bootstrap the API in integration tests.</summary>
public partial class Program;
