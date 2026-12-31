package frpcclient

import (
	"testing"

	pb "cnb.cool/sixkun/sixfrp-client-proto/sixfrp/client_pb"
	"google.golang.org/protobuf/proto"
)

type stopRecorder struct {
	ClientHandler
	stopped bool
}

func (handler *stopRecorder) Stop() { handler.stopped = true }

func TestStopFRPCTargetsRequestedInstance(t *testing.T) {
	const parent = "test.c.node"
	service := &Service{opts: options{clientID: parent}, controller: NewClientController()}
	first, second := &stopRecorder{}, &stopRecorder{}
	service.controller.Add(parent+"@1", "server-1", first)
	service.controller.Add(parent+"@2", "server-2", second)

	stop := func(target string) {
		t.Helper()
		data, err := proto.Marshal(&pb.StopFRPShadowClientRequest{ClientId: &target})
		if err != nil {
			t.Fatal(err)
		}
		response := service.handleServerMessage(&pb.ServerMessage{
			Event:    pb.ClientEvent_CLIENT_EVENT_STOP_FRPC,
			ClientId: parent,
			Data:     data,
		})
		if response.GetEvent() != pb.ClientEvent_CLIENT_EVENT_STOP_FRPC {
			t.Fatalf("stop %s: %s", target, response.GetData())
		}
	}

	stop(parent + "@1")
	if !first.stopped || service.controller.Get(parent+"@1", "server-1") != nil {
		t.Fatal("target instance was not stopped and removed")
	}
	if second.stopped || service.controller.Get(parent+"@2", "server-2") != second {
		t.Fatal("stopping one instance affected its sibling")
	}
	stop(parent)
	if !second.stopped || len(service.controller.List()) != 0 {
		t.Fatal("stopping the parent should stop all remaining instances")
	}
}
