var builder = DistributedApplication.CreateBuilder(args);

// Add project resources here, e.g.:
// builder.AddProject<Projects.{{PROJECT_NAME}}_Api>("api");

builder.Build().Run();
