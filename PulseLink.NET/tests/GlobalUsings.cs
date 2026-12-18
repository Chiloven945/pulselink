global using Microsoft.VisualStudio.TestTools.UnitTesting;
global using Newtonsoft.Json.Linq;
global using PulseLink.Patterns;
global using PulseLink.Protocol.Coyote.V3;
global using PulseLink.Transport;
global using PulseLink.Runtime;
global using PulseLink.Devices;

[assembly: Parallelize(Scope = ExecutionScope.ClassLevel)]