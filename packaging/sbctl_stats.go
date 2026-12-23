// Compiled into cmd/sing-box so hosts need no separate gRPC client.
package main

import (
	"context"
	"encoding/json"
	"os"
	"time"

	api "github.com/sagernet/sing-box/experimental/v2rayapi"
	"github.com/spf13/cobra"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

func init() {
	mainCommand.AddCommand(&cobra.Command{Use: "sbctl-stats-version", Args: cobra.NoArgs, Run: func(cmd *cobra.Command, args []string) { cmd.SetOut(os.Stdout); cmd.Println("2") }})
	mainCommand.AddCommand(&cobra.Command{
		Use: "sbctl-stats", Short: "Read and reset local sbctl counters", Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx, cancel := context.WithTimeout(cmd.Context(), 5*time.Second)
			defer cancel()
			conn, err := grpc.NewClient("passthrough:///127.0.0.1:19847", grpc.WithTransportCredentials(insecure.NewCredentials()))
			if err != nil {
				return err
			}
			defer conn.Close()
			var reply api.QueryStatsResponse
			// The server registers the V2Ray-compatible service name at init.
			err = conn.Invoke(ctx, "/"+api.StatsService_ServiceDesc.ServiceName+"/QueryStats", &api.QueryStatsRequest{Reset_: true}, &reply)
			if err != nil {
				return err
			}
			result := make(map[string]int64)
			for _, item := range reply.Stat {
				result[item.Name] = item.Value
			}
			return json.NewEncoder(os.Stdout).Encode(result)
		},
	})
}
