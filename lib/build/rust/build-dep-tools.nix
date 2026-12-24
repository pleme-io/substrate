{ lib }:

let
  table = {
    "prost-build" = [ "protobuf" ];
    "tonic-build" = [ "protobuf" ];
    "tonic-prost-build" = [ "protobuf" ];
  };
in
{
  inherit table;
  toolsFor = names: lib.unique (lib.concatMap (n: table.${n} or [ ]) names);
}
