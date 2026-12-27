{ fenix }:
rec {
  serves = system: fenix == null || !(fenix ? packages) || fenix.packages ? ${system};
  among = builtins.filter serves;
}
