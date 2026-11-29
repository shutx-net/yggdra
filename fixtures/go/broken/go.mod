module example.com/broken

go 1.27.0

require example.com/brokendep v0.0.0

replace example.com/brokendep => ../brokendep
