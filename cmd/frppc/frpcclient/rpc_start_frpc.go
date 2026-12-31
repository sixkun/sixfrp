package frpcclient

import (
	"cnb.cool/sixkun/sixfrp/v2/cmd/frppc/facades"

	pb "cnb.cool/sixkun/sixfrp-client-proto/sixfrp/client_pb"
)

func (s *Service) handleStartFRPCWrapped(req *pb.StartFRPShadowClientRequest) (*pb.StartFRPShadowClientResponse, error) {
	targetClientID := req.GetClientId()
	if targetClientID == "" {
		targetClientID = s.opts.clientID
	}
	facades.Log().Infof("start frpc requested, origin_client_id=%s target_client_id=%s", s.opts.clientID, targetClientID)

	if err := s.pullConfigForID(s.Context(), targetClientID); err != nil {
		return &pb.StartFRPShadowClientResponse{
			Status: &pb.Status{Code: pb.RespCode_RESP_CODE_INVALID, Message: err.Error()},
		}, err
	}

	return &pb.StartFRPShadowClientResponse{
		Status: &pb.Status{Code: pb.RespCode_RESP_CODE_SUCCESS, Message: "ok"},
	}, nil
}
