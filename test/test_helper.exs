File.rm_rf!(Path.expand("../tmp/test-data", __DIR__))
File.rm_rf!(Path.expand("../tmp/test-uploads", __DIR__))
File.rm_rf!(Path.expand("../tmp/test-generated", __DIR__))

ExUnit.start()
