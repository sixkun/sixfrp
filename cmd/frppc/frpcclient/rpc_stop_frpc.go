package frpcclient

import (
	"cnb.cool/sixkun/sixfrp/v2/cmd/frppc/facades"

	pb "cnb.cool/sixkun/sixfrp-client-proto/sixfrp/client_pb"
)

func (s *Service) handleStopFRPCWrapped(req *pb.StopFRPShadowClientRequest) (*pb.StopFRPShadowClientResponse, error) {
	targetClientID := req.GetClientId()
	facades.Log().Infof("stop frpc requested, origin_client_id=%s target_client_id=%s", s.opts.clientID, targetClientID)
	if targetClientID == "" || targetClientID == s.opts.clientID {
		s.controller.StopAll()
		s.controller.DeleteAll()
	} else {
		s.controller.StopByClient(targetClientID)
		s.controller.DeleteByClient(targetClientID)
	}

	return &pb.StopFRPShadowClientResponse{
		Status: &pb.Status{Code: pb.RespCode_RESP_CODE_SUCCESS, Message: "ok"},
	}, nil
}
